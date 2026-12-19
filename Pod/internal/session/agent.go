package session

import (
	"bufio"
	"context"
	"errors"
	"fmt"
	"io"
	"log"
	"os/exec"
	"os/user"
	"strconv"
	"strings"
	"sync"

	"github.com/godbus/dbus/v5"

	"klara/pod/internal/bus"
	"klara/pod/internal/pam"
)

const (
	polkitName  = "org.freedesktop.PolicyKit1"
	polkitPath  = "/org/freedesktop/PolicyKit1/Authority"
	polkitIface = polkitName + ".Authority"
	agentPath   = "/org/klara/PolicyKit1/AuthenticationAgent"
)

// polkit's setuid helper checks the password and tells polkitd; the agent
// itself cannot grant anything.
var helperPaths = []string{"/usr/lib/polkit-1/polkit-agent-helper-1", "/usr/libexec/polkit-agent-helper-1",
	"/usr/lib/policykit-1/polkit-agent-helper-1", "/usr/libexec/polkit-1/polkit-agent-helper-1"}

// AuthRequest is shown as "… wants to make changes".
type AuthRequest struct {
	ID       string `json:"id"`
	Action   string `json:"action"`
	Message  string `json:"message"`
	User     string `json:"user"`
	RealName string `json:"real_name"`
}

type pendingAuth struct {
	AuthRequest
	cookie string
	done   chan error // nil: authorised
	busy   bool
}

// agent is the session's polkit authentication agent.
type agent struct {
	conn   *dbus.Conn
	uid    int
	notify func(topic string, v any)
	verify func(ctx context.Context, user, cookie, password string) error

	mu      sync.Mutex
	next    int
	pending map[string]*pendingAuth
}

func newAgent(conn *dbus.Conn, uid int, notify func(string, any)) *agent {
	return &agent{conn: conn, uid: uid, notify: notify, verify: runHelper, pending: map[string]*pendingAuth{}}
}

type subject struct {
	Kind    string
	Details map[string]dbus.Variant
}

func (a *agent) register(sessionID string) error {
	if err := a.conn.Export(a, agentPath, polkitName+".AuthenticationAgent"); err != nil {
		return err
	}
	s := subject{"unix-session", map[string]dbus.Variant{"session-id": dbus.MakeVariant(sessionID)}}
	return a.conn.Object(polkitName, polkitPath).Call(polkitIface+".RegisterAuthenticationAgent", 0, s, "en_US.UTF-8", agentPath).Err
}

func dbusFail(name, msg string) *dbus.Error {
	return dbus.NewError(polkitName+".Error."+name, []any{msg})
}

type identity struct {
	Kind    string
	Details map[string]dbus.Variant
}

// BeginAuthentication is called by polkitd and returns when it is settled.
func (a *agent) BeginAuthentication(sender dbus.Sender, action, message, icon string, details map[string]string, cookie string, ids []identity) *dbus.Error {
	var owner string
	if err := a.conn.BusObject().Call("org.freedesktop.DBus.GetNameOwner", 0, polkitName).Store(&owner); err != nil || owner != string(sender) {
		return dbusFail("NotAuthorized", "only polkit may ask")
	}
	who := a.pick(ids)
	if who == nil {
		return dbusFail("Failed", "nobody here can authorise this")
	}
	a.mu.Lock()
	a.next++
	real, _, _ := strings.Cut(who.Name, ",")
	p := &pendingAuth{AuthRequest: AuthRequest{ID: strconv.Itoa(a.next), Action: action, Message: message,
		User: who.Username, RealName: cmpOr(real, who.Username)}, cookie: cookie, done: make(chan error, 1)}
	a.pending[p.ID] = p
	a.mu.Unlock()
	a.notify("session.auth_requested", p.AuthRequest)
	err := <-p.done
	a.mu.Lock()
	delete(a.pending, p.ID)
	a.mu.Unlock()
	a.notify("session.auth_finished", map[string]string{"id": p.ID})
	if err != nil {
		return dbusFail("Cancelled", err.Error())
	}
	return nil
}

func (a *agent) CancelAuthentication(cookie string) *dbus.Error {
	a.mu.Lock()
	defer a.mu.Unlock()
	for _, p := range a.pending {
		if p.cookie == cookie {
			settle(p, errors.New("cancelled"))
		}
	}
	return nil
}

func settle(p *pendingAuth, err error) {
	select {
	case p.done <- err:
	default:
	}
}

// pick prefers the person at the screen to another administrator.
func (a *agent) pick(ids []identity) (first *user.User) {
	for _, i := range ids {
		uid, ok := i.Details["uid"].Value().(uint32)
		if i.Kind != "unix-user" || !ok {
			continue
		}
		u, err := user.LookupId(strconv.Itoa(int(uid)))
		if err != nil {
			continue
		}
		if int(uid) == a.uid {
			return u
		}
		if first == nil {
			first = u
		}
	}
	return first
}

func (a *agent) waiting() []AuthRequest {
	a.mu.Lock()
	defer a.mu.Unlock()
	out := []AuthRequest{}
	for _, p := range a.pending {
		out = append(out, p.AuthRequest)
	}
	return out
}

func (a *agent) respond(ctx context.Context, id, password string, cancel bool) error {
	a.mu.Lock()
	p := a.pending[id]
	if p == nil || p.busy {
		a.mu.Unlock()
		return bus.Errorf("not_found", "This question is no longer open.")
	}
	if cancel {
		settle(p, errors.New("cancelled by the user"))
		a.mu.Unlock()
		return nil
	}
	p.busy = true
	a.mu.Unlock()
	err := a.verify(ctx, p.User, p.cookie, password)
	a.mu.Lock()
	p.busy = false
	if err == nil {
		settle(p, nil)
	}
	a.mu.Unlock()
	return passwordError(err)
}

// runHelper speaks the helper's line protocol: the cookie, then answers to
// its PAM prompts; it ends with SUCCESS or FAILURE.
func runHelper(ctx context.Context, name, cookie, password string) error {
	var helper string
	for _, p := range helperPaths {
		if pathExists(p) {
			helper = p
			break
		}
	}
	if helper == "" {
		return pam.ErrUnavailable
	}
	if strings.ContainsAny(password, "\n\x00") {
		return pam.ErrWrongPassword
	}
	cmd := exec.CommandContext(ctx, helper, name)
	in, err := cmd.StdinPipe()
	if err != nil {
		return err
	}
	out, err := cmd.StdoutPipe()
	if err != nil {
		return err
	}
	if err := cmd.Start(); err != nil {
		return err
	}
	defer cmd.Wait()
	defer in.Close()
	return helperDialog(in, out, cookie, password)
}

func helperDialog(in io.Writer, out io.Reader, cookie, password string) error {
	fmt.Fprintln(in, cookie)
	asked := 0
	for sc := bufio.NewScanner(out); sc.Scan(); {
		switch word, _, _ := strings.Cut(sc.Text(), " "); word {
		case "PAM_PROMPT_ECHO_OFF":
			if asked++; asked > 1 {
				return pam.ErrWrongPassword
			}
			fmt.Fprintln(in, password)
		case "PAM_PROMPT_ECHO_ON":
			return pam.ErrUnavailable
		case "SUCCESS":
			return nil
		case "FAILURE":
			return pam.ErrWrongPassword
		case "PAM_ERROR_MSG", "PAM_TEXT_INFO":
			fmt.Fprintln(in) // it waits for an acknowledgement
		}
	}
	log.Print("polkit helper ended without an answer")
	return pam.ErrUnavailable
}

func passwordError(err error) error {
	switch {
	case err == nil:
		return nil
	case errors.Is(err, pam.ErrWrongPassword):
		return bus.Errorf("wrong_password", "The password is wrong.")
	case errors.Is(err, pam.ErrUnavailable):
		return bus.Errorf("unavailable", "The password cannot be checked on this system.")
	}
	return err
}
