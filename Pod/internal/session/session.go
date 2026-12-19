// Package session is sessiond: locking, power and accounts for the person
// logged in to Klara. It runs as that person; root's work is done by logind,
// AccountsService and polkit.
package session

import (
	"context"
	"encoding/json"
	"fmt"
	"log"
	"os"
	"os/user"
	"strconv"
	"sync"
	"time"

	"github.com/godbus/dbus/v5"

	"klara/pod/internal/bus"
	"klara/pod/internal/pam"
)

const (
	loginName  = "org.freedesktop.login1"
	loginPath  = "/org/freedesktop/login1"
	loginIface = loginName + ".Manager"
)

type Service struct {
	me       *user.User
	socket   string
	conn     *dbus.Conn // nil without a system bus
	accounts *accounts
	agent    *agent
	guard    *guard
	session  dbus.ObjectPath // logind session, "" if none
	id       string

	mu      sync.Mutex
	client  *bus.Client
	locked  bool
	inhibit *os.File // delays sleep until the screen is locked
}

func New(socket string) (*Service, error) {
	me, err := user.Current()
	if err != nil {
		return nil, err
	}
	conn, err := dbus.ConnectSystemBus()
	if err != nil {
		log.Printf("no system bus: %v", err)
		conn = nil
	}
	return newService(socket, me, conn, pam.System().Check), nil
}

func newService(socket string, me *user.User, conn *dbus.Conn, check func(user, password string) error) *Service {
	uid, _ := strconv.Atoi(me.Uid)
	g := &guard{check: check, now: time.Now}
	s := &Service{me: me, socket: socket, conn: conn, guard: g}
	s.accounts = &accounts{conn: conn, passwd: "/etc/passwd", me: uid, home: me.HomeDir, check: g.Check}
	if conn != nil {
		s.agent = newAgent(conn, uid, s.publish)
	}
	return s
}

// guard slows guessing down: after five wrong passwords in a row every
// further try costs half a minute.
type guard struct {
	mu    sync.Mutex
	wrong int
	until time.Time
	check func(user, password string) error
	now   func() time.Time
}

func (g *guard) Check(user, password string) error {
	g.mu.Lock() // one at a time
	defer g.mu.Unlock()
	if left := g.until.Sub(g.now()); left > 0 {
		secs := int(left.Seconds()) + 1
		detail, _ := json.Marshal(map[string]int{"retry_after": secs})
		return &bus.Error{Code: "throttled", Message: fmt.Sprintf("Too many attempts. Try again in %d seconds.", secs), Detail: detail}
	}
	err := g.check(user, password)
	if err == nil {
		g.wrong = 0
	} else if err == pam.ErrWrongPassword {
		if g.wrong++; g.wrong >= 5 {
			g.until = g.now().Add(30 * time.Second)
		}
	}
	return passwordError(err)
}

// Run serves until ctx ends, reconnecting to the bus.
func (s *Service) Run(ctx context.Context) error {
	if s.conn != nil {
		defer s.conn.Close()
		s.findSession()
		if s.session != "" {
			if err := s.agent.register(s.id); err != nil {
				log.Printf("polkit agent: %v", err)
			} else {
				log.Print("polkit agent registered")
			}
			go s.watchLogin(ctx)
		}
	}
	for {
		err := s.serve(ctx)
		if ctx.Err() != nil {
			return nil
		}
		if bus.AsError(err).Code == "offer_taken" {
			return err
		}
		select {
		case <-ctx.Done():
			return nil
		case <-time.After(time.Second):
		}
	}
}

func (s *Service) serve(ctx context.Context) error {
	c, err := bus.Dial(s.socket, nil, s.request)
	if err != nil {
		return err
	}
	defer c.Close()
	if err := c.Offer(ctx, "session.info", "session.lock", "session.unlock", "session.power", "session.auth_respond",
		"account.list", "account.update", "account.set_password", "account.create", "account.delete"); err != nil {
		return err
	}
	s.mu.Lock()
	s.client = c
	s.mu.Unlock()
	defer func() { s.mu.Lock(); s.client = nil; s.mu.Unlock() }()
	s.publish("session.ready", struct{}{})
	log.Printf("serving on %s", s.socket)
	select {
	case <-ctx.Done():
		return nil
	case <-c.Done():
		return bus.ErrClosed
	}
}

func (s *Service) publish(topic string, v any) {
	s.mu.Lock()
	c := s.client
	s.mu.Unlock()
	if c != nil {
		if err := c.Notice(topic, v); err != nil {
			log.Printf("notice %s: %v", topic, err)
		}
	}
}

// ── logind ────────────────────────────────────────────────────────────────

func (s *Service) login() dbus.BusObject { return s.conn.Object(loginName, loginPath) }

// findSession finds our logind session: the one we run in, or (under the
// user manager, which is in none) the person's graphical one.
func (s *Service) findSession() {
	type ref struct {
		ID   string
		Path dbus.ObjectPath
	}
	if id := os.Getenv("XDG_SESSION_ID"); id != "" && s.login().Call(loginIface+".GetSession", 0, id).Store(&s.session) == nil {
		s.id = id
		return
	}
	uid, _ := strconv.Atoi(s.me.Uid)
	var p dbus.ObjectPath
	if s.login().Call(loginIface+".GetUser", 0, uint32(uid)).Store(&p) != nil {
		return
	}
	v, err := s.conn.Object(loginName, p).GetProperty(loginName + ".User.Display")
	var r ref
	if err == nil && v.Store(&r) == nil && r.ID != "" {
		s.session, s.id = r.Path, r.ID
	}
}

func (s *Service) holdSleep() {
	var fd dbus.UnixFD
	if err := s.login().Call(loginIface+".Inhibit", 0, "sleep", "Klara", "Locks the screen first", "delay").Store(&fd); err != nil {
		return
	}
	s.mu.Lock()
	s.inhibit = os.NewFile(uintptr(fd), "inhibit")
	s.mu.Unlock()
}

func (s *Service) releaseSleep() {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.inhibit != nil {
		s.inhibit.Close()
		s.inhibit = nil
	}
}

// watchLogin locks when logind says so (loginctl lock-session, lid) and
// before the machine sleeps.
func (s *Service) watchLogin(ctx context.Context) {
	ch := make(chan *dbus.Signal, 16)
	s.conn.Signal(ch)
	s.conn.AddMatchSignal(dbus.WithMatchSender(loginName), dbus.WithMatchInterface(loginIface), dbus.WithMatchMember("PrepareForSleep"))
	s.conn.AddMatchSignal(dbus.WithMatchSender(loginName), dbus.WithMatchObjectPath(s.session))
	s.holdSleep()
	for {
		select {
		case <-ctx.Done():
			return
		case sig, ok := <-ch:
			if !ok {
				return
			}
			switch sig.Name {
			case loginName + ".Session.Lock":
				s.publish("session.lock_requested", struct{}{})
			case loginName + ".Session.Unlock":
				// Only root or the person (from another login) can ask for it.
				s.setLocked(false)
				s.publish("session.unlocked", struct{}{})
			case loginIface + ".PrepareForSleep":
				if len(sig.Body) == 1 && sig.Body[0] == true {
					s.publish("session.lock_requested", struct{}{})
					// The shell answers with session.lock, which lets go.
					time.AfterFunc(3*time.Second, s.releaseSleep)
				} else {
					s.releaseSleep()
					s.holdSleep()
					s.publish("session.woke", struct{}{})
				}
			}
		}
	}
}

func (s *Service) setLocked(on bool) {
	s.mu.Lock()
	s.locked = on
	s.mu.Unlock()
	if s.conn != nil && s.session != "" {
		s.conn.Object(loginName, s.session).Call(loginName+".Session.SetLockedHint", dbus.FlagNoReplyExpected, on)
	}
}

var powerMethods = map[string]string{"shutdown": "PowerOff", "restart": "Reboot", "sleep": "Suspend"}

// can reports which power actions exist here; "challenge" means after a
// password, which our agent asks for.
func (s *Service) can() map[string]bool {
	out := map[string]bool{"shutdown": false, "restart": false, "sleep": false}
	if s.conn == nil {
		return out
	}
	for k, m := range powerMethods {
		var r string
		if s.login().Call(loginIface+".Can"+m, 0).Store(&r) == nil {
			out[k] = r == "yes" || r == "challenge"
		}
	}
	return out
}

// ── requests ──────────────────────────────────────────────────────────────

func (s *Service) request(ctx context.Context, m *bus.Message) (any, error) {
	var p struct {
		Password    string `json:"password"`
		OldPassword string `json:"old_password"`
		Action      string `json:"action"`
		ID          string `json:"id"`
		Cancel      bool   `json:"cancel"`
		DeleteFiles bool   `json:"delete_files"`
		AccountChange
	}
	if len(m.Payload) > 0 {
		if json.Unmarshal(m.Payload, &p) != nil {
			return nil, bus.Errorf("bad_request", "bad payload") // never echo it: it may hold a password
		}
	}
	none := struct{}{}
	deref := func(s *string) string {
		if s == nil {
			return ""
		}
		return *s
	}
	switch m.Topic {
	case "session.info":
		list, err := s.accounts.list(ctx)
		if err != nil {
			return nil, err
		}
		var me *Account
		for i := range list {
			if list[i].Me {
				me = &list[i]
			}
		}
		asks := []AuthRequest{}
		if s.agent != nil {
			asks = s.agent.waiting()
		}
		return map[string]any{"account": me, "can": s.can(), "auth": asks, "can_edit_accounts": s.accounts.service()}, nil

	case "session.lock": // the shell has covered the screen
		s.setLocked(true)
		s.releaseSleep()
		return none, nil

	case "session.unlock":
		if err := s.guard.Check(s.me.Username, p.Password); err != nil {
			return nil, err
		}
		s.setLocked(false)
		return none, nil

	case "session.power":
		method, ok := powerMethods[p.Action]
		if !ok {
			return nil, bus.Errorf("bad_request", "unknown action")
		}
		if s.conn == nil {
			return nil, bus.Errorf("service_missing", "This system cannot do that.")
		}
		return none, call(ctx, s.login(), loginIface+"."+method, nil, true)

	case "session.auth_respond":
		if s.agent == nil {
			return nil, bus.Errorf("not_found", "nothing to answer")
		}
		return none, s.agent.respond(ctx, p.ID, p.Password, p.Cancel)

	case "account.list":
		list, err := s.accounts.list(ctx)
		return map[string]any{"accounts": list, "can_edit": s.accounts.service()}, err

	case "account.update":
		return none, s.changed(s.accounts.update(ctx, p.AccountChange))
	case "account.set_password":
		return none, s.accounts.setPassword(ctx, p.UserName, p.OldPassword, p.Password)
	case "account.create":
		return none, s.changed(s.accounts.create(ctx, p.UserName, deref(p.RealName), p.Password, p.Admin != nil && *p.Admin))
	case "account.delete":
		return none, s.changed(s.accounts.remove(ctx, p.UserName, p.DeleteFiles))
	}
	return nil, bus.Errorf("bad_request", "unknown command %s", m.Topic)
}

// changed tells every view to read the accounts again, also after an error:
// part of the change may have happened.
func (s *Service) changed(err error) error {
	s.publish("account.changed", struct{}{})
	return err
}
