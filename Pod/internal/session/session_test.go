package session

import (
	"bufio"
	"context"
	"os"
	"os/exec"
	"os/user"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/godbus/dbus/v5"

	"klara/pod/internal/bus"
	"klara/pod/internal/pam"
)

// privateBus starts a message bus of our own that stands in for the system
// bus: the real accounts and the real machine are never touched.
func privateBus(t *testing.T) string {
	t.Helper()
	if _, err := exec.LookPath("dbus-daemon"); err != nil {
		t.Skip("dbus-daemon is not installed")
	}
	cmd := exec.Command("dbus-daemon", "--session", "--nofork", "--print-address", "--address=unix:path="+t.TempDir()+"/bus")
	out, _ := cmd.StdoutPipe()
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { cmd.Process.Kill(); cmd.Wait() })
	line, err := bufio.NewReader(out).ReadString('\n')
	if err != nil {
		t.Fatal(err)
	}
	return strings.TrimSpace(line)
}

func connect(t *testing.T, addr string) *dbus.Conn {
	t.Helper()
	c, err := dbus.Connect(addr)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { c.Close() })
	return c
}

// fakeRoot plays AccountsService, logind and polkitd.
type fakeRoot struct {
	conn  *dbus.Conn
	mu    sync.Mutex
	users map[dbus.ObjectPath]map[string]dbus.Variant
	calls []string
	agent string // unique name of the registered agent
}

func (f *fakeRoot) log(s string) { f.mu.Lock(); f.calls = append(f.calls, s); f.mu.Unlock() }
func (f *fakeRoot) has(s string) bool {
	f.mu.Lock()
	defer f.mu.Unlock()
	for _, c := range f.calls {
		if strings.HasPrefix(c, s) {
			return true
		}
	}
	return false
}

func (f *fakeRoot) add(uid uint64, name, real string, kind int32) dbus.ObjectPath {
	p := dbus.ObjectPath("/org/freedesktop/Accounts/User" + strconv.Itoa(int(uid)))
	f.mu.Lock()
	f.users[p] = map[string]dbus.Variant{"Uid": dbus.MakeVariant(uid), "UserName": dbus.MakeVariant(name),
		"RealName": dbus.MakeVariant(real), "AccountType": dbus.MakeVariant(kind), "SystemAccount": dbus.MakeVariant(false),
		"IconFile": dbus.MakeVariant(""), "AutomaticLogin": dbus.MakeVariant(false)}
	f.mu.Unlock()
	u := &fakeUser{f, p}
	f.conn.Export(u, p, userIface)
	f.conn.Export(u, p, "org.freedesktop.DBus.Properties")
	return p
}

type fakeUser struct {
	f *fakeRoot
	p dbus.ObjectPath
}

func (u *fakeUser) set(k string, v any) *dbus.Error {
	u.f.mu.Lock()
	u.f.users[u.p][k] = dbus.MakeVariant(v)
	u.f.mu.Unlock()
	return nil
}
func (u *fakeUser) GetAll(string) (map[string]dbus.Variant, *dbus.Error) {
	u.f.mu.Lock()
	defer u.f.mu.Unlock()
	out := map[string]dbus.Variant{}
	for k, v := range u.f.users[u.p] {
		out[k] = v
	}
	return out, nil
}
func (u *fakeUser) SetRealName(s string) *dbus.Error     { return u.set("RealName", s) }
func (u *fakeUser) SetIconFile(s string) *dbus.Error     { return u.set("IconFile", s) }
func (u *fakeUser) SetAccountType(k int32) *dbus.Error   { return u.set("AccountType", k) }
func (u *fakeUser) SetAutomaticLogin(b bool) *dbus.Error { return u.set("AutomaticLogin", b) }
func (u *fakeUser) SetPassword(hash, hint string) *dbus.Error {
	u.f.log("password " + string(u.p) + " " + hash)
	return nil
}

type fakeAccounts struct{ f *fakeRoot }

func (a fakeAccounts) Get(_, name string) (dbus.Variant, *dbus.Error) {
	return dbus.MakeVariant("23"), nil
}
func (a fakeAccounts) ListCachedUsers() ([]dbus.ObjectPath, *dbus.Error) {
	a.f.mu.Lock()
	defer a.f.mu.Unlock()
	out := []dbus.ObjectPath{}
	for p := range a.f.users {
		out = append(out, p)
	}
	return out, nil
}
func (a fakeAccounts) find(k string, want any) (dbus.ObjectPath, *dbus.Error) {
	a.f.mu.Lock()
	defer a.f.mu.Unlock()
	for p, u := range a.f.users {
		if u[k].Value() == want {
			return p, nil
		}
	}
	return "/", dbus.NewError(accountsName+".Error.Failed", []any{"no user"})
}
func (a fakeAccounts) FindUserById(id int64) (dbus.ObjectPath, *dbus.Error) {
	return a.find("Uid", uint64(id))
}
func (a fakeAccounts) FindUserByName(n string) (dbus.ObjectPath, *dbus.Error) {
	return a.find("UserName", n)
}
func (a fakeAccounts) CreateUser(name, real string, kind int32) (dbus.ObjectPath, *dbus.Error) {
	if name == "refused" {
		return "/", dbus.NewError(accountsName+".Error.PermissionDenied", []any{"no"})
	}
	return a.f.add(59001, name, real, kind), nil
}
func (a fakeAccounts) DeleteUser(id int64, files bool) *dbus.Error {
	a.f.log("delete " + strconv.Itoa(int(id)) + " " + strconv.FormatBool(files))
	return nil
}

type fakeLogin struct{ f *fakeRoot }

const fakeSession = dbus.ObjectPath("/org/freedesktop/login1/session/_31")

func (l fakeLogin) GetSession(string) (dbus.ObjectPath, *dbus.Error) { return fakeSession, nil }
func (l fakeLogin) CanPowerOff() (string, *dbus.Error)               { return "yes", nil }
func (l fakeLogin) CanReboot() (string, *dbus.Error)                 { return "challenge", nil }
func (l fakeLogin) CanSuspend() (string, *dbus.Error)                { return "na", nil }
func (l fakeLogin) Reboot(bool) *dbus.Error                          { l.f.log("reboot"); return nil }
func (l fakeLogin) SetLockedHint(on bool) *dbus.Error {
	l.f.log("hint " + strconv.FormatBool(on))
	return nil
}

type fakePolkit struct{ f *fakeRoot }

func (p fakePolkit) RegisterAuthenticationAgent(sender dbus.Sender, _ subject, _, path string) *dbus.Error {
	p.f.mu.Lock()
	p.f.agent = string(sender)
	p.f.mu.Unlock()
	return nil
}

type env struct {
	root *fakeRoot
	svc  *Service
	c    *bus.Client
	seen chan *bus.Message
	ctx  context.Context
	me   *user.User
}

func setup(t *testing.T) *env {
	t.Setenv("XDG_SESSION_ID", "1")
	addr := privateBus(t)
	f := &fakeRoot{conn: connect(t, addr), users: map[dbus.ObjectPath]map[string]dbus.Variant{}}
	f.conn.Export(fakeAccounts{f}, "/org/freedesktop/Accounts", accountsIface)
	f.conn.Export(fakeAccounts{f}, "/org/freedesktop/Accounts", "org.freedesktop.DBus.Properties")
	f.conn.Export(fakeLogin{f}, loginPath, loginIface)
	f.conn.Export(fakeLogin{f}, fakeSession, loginName+".Session")
	f.conn.Export(fakePolkit{f}, polkitPath, polkitIface)
	for _, n := range []string{accountsName, loginName, polkitName} {
		if _, err := f.conn.RequestName(n, 0); err != nil {
			t.Fatal(err)
		}
	}
	me, err := user.Current()
	if err != nil {
		t.Fatal(err)
	}
	me = &user.User{Uid: me.Uid, Username: me.Username, HomeDir: t.TempDir()}
	uid, _ := strconv.Atoi(me.Uid)
	f.add(uint64(uid), me.Username, "Me Myself", 1)
	f.add(59000, "ana", "Ana", 0)

	sock := filepath.Join(t.TempDir(), "bus")
	l, err := bus.Listen(sock)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { l.Close() })
	go bus.NewBroker().Serve(l)
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	t.Cleanup(cancel)
	seen := make(chan *bus.Message, 64)
	c, err := bus.Dial(sock, func(m *bus.Message) { seen <- m }, nil)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(c.Close)
	if err := c.Subscribe(ctx, "session.*", "account.*"); err != nil {
		t.Fatal(err)
	}
	svc := newService(sock, me, connect(t, addr), func(u, p string) error {
		if u == me.Username && p == "right" {
			return nil
		}
		return pam.ErrWrongPassword
	})
	svc.accounts.passwd = "/dev/null"
	go svc.Run(ctx)
	e := &env{f, svc, c, seen, ctx, me}
	e.wait(t, "session.ready")
	return e
}

func (e *env) wait(t *testing.T, topic string) string {
	t.Helper()
	for {
		select {
		case m := <-e.seen:
			if m.Topic == topic {
				return string(m.Payload)
			}
		case <-e.ctx.Done():
			t.Fatalf("no %s", topic)
		}
	}
}

func (e *env) ask(topic string, p map[string]any, out any) string {
	if err := e.c.Request(e.ctx, topic, p, out); err != nil {
		return bus.AsError(err).Code
	}
	return ""
}

func TestLockAndPower(t *testing.T) {
	e := setup(t)
	var info struct {
		Account Account         `json:"account"`
		Can     map[string]bool `json:"can"`
	}
	if c := e.ask("session.info", nil, &info); c != "" || info.Account.RealName != "Me Myself" || !info.Account.Admin {
		t.Fatalf("%s %+v", c, info)
	}
	if !info.Can["shutdown"] || !info.Can["restart"] || info.Can["sleep"] {
		t.Errorf("can: %v", info.Can)
	}
	e.ask("session.lock", nil, nil)
	if c := e.ask("session.unlock", map[string]any{"password": "wrong"}, nil); c != "wrong_password" {
		t.Errorf("wrong password: %q", c)
	}
	if c := e.ask("session.unlock", map[string]any{"password": "right"}, nil); c != "" {
		t.Errorf("right password: %q", c)
	}
	if c := e.ask("session.power", map[string]any{"action": "restart"}, nil); c != "" || !e.root.has("reboot") {
		t.Errorf("restart: %q", c)
	}
	if c := e.ask("session.power", map[string]any{"action": "format"}, nil); c != "bad_request" {
		t.Errorf("nonsense: %q", c)
	}
	e.root.conn.Emit(fakeSession, loginName+".Session.Lock")
	e.wait(t, "session.lock_requested")
	e.root.conn.Emit(loginPath, loginIface+".PrepareForSleep", true)
	e.wait(t, "session.lock_requested")
	if !e.root.has("hint true") || !e.root.has("hint false") {
		t.Error("logind was not told")
	}
}

func TestGuessingIsSlowedDown(t *testing.T) {
	now := time.Unix(0, 0)
	g := &guard{now: func() time.Time { return now }, check: func(_, p string) error {
		if p == "right" {
			return nil
		}
		return pam.ErrWrongPassword
	}}
	for i := 0; i < 5; i++ {
		g.Check("u", "x")
	}
	if c := bus.AsError(g.Check("u", "right")).Code; c != "throttled" {
		t.Errorf("sixth try: %s", c)
	}
	now = now.Add(31 * time.Second)
	if err := g.Check("u", "right"); err != nil {
		t.Error(err)
	}
}

func TestAccounts(t *testing.T) {
	e := setup(t)
	if c := e.ask("account.update", map[string]any{"user_name": "ana", "real_name": "Ana Maria"}, nil); c != "" {
		t.Fatal(c)
	}
	e.wait(t, "account.changed")
	var l struct{ Accounts []Account }
	e.ask("account.list", nil, &l)
	if len(l.Accounts) != 2 || !l.Accounts[0].Me || l.Accounts[1].RealName != "Ana Maria" {
		t.Fatalf("%+v", l)
	}
	if c := e.ask("account.create", map[string]any{"user_name": "boris", "real_name": "Boris", "password": "s3cret"}, nil); c != "" {
		t.Fatal(c)
	}
	if !e.root.has("password /org/freedesktop/Accounts/User59001 $") {
		t.Error("the new password must arrive hashed")
	}
	for _, x := range []struct {
		topic string
		p     map[string]any
		want  string
	}{
		{"account.create", map[string]any{"user_name": "../x", "real_name": "X", "password": "abcd"}, "bad_name"},
		{"account.create", map[string]any{"user_name": "x", "real_name": "a:b", "password": "abcd"}, "bad_name"},
		{"account.create", map[string]any{"user_name": "x", "real_name": "X", "password": "a"}, "bad_password"},
		{"account.create", map[string]any{"user_name": "root", "real_name": "X", "password": "abcd"}, "exists"},
		{"account.create", map[string]any{"user_name": "refused", "real_name": "X", "password": "abcd"}, "denied"},
		{"account.delete", map[string]any{"user_name": e.me.Username}, "own_account"},
		{"account.delete", map[string]any{"user_name": "nobody-here"}, "not_found"},
		{"account.update", map[string]any{"user_name": e.me.Username, "admin": false}, "last_admin"},
		{"account.set_password", map[string]any{"user_name": e.me.Username, "old_password": "wrong", "password": "abcd"}, "wrong_password"},
		{"account.set_password", map[string]any{"user_name": e.me.Username, "old_password": "right", "password": "abcd"}, ""},
		{"account.delete", map[string]any{"user_name": "ana", "delete_files": true}, ""},
	} {
		if c := e.ask(x.topic, x.p, nil); c != x.want {
			t.Errorf("%s %v: %q, want %q", x.topic, x.p, c, x.want)
		}
	}
	if !e.root.has("delete 59000 true") {
		t.Error("ana was not deleted")
	}
}

func TestOwnPictureWithoutTheService(t *testing.T) {
	me, _ := user.Current()
	uid, _ := strconv.Atoi(me.Uid)
	home := t.TempDir()
	a := &accounts{me: uid, home: home, passwd: "/etc/passwd"}
	pic := filepath.Join(home, "p.png")
	os.WriteFile(pic, []byte("png"), 0o600)
	if err := a.update(context.Background(), AccountChange{UserName: me.Username, Icon: &pic}); err != nil {
		t.Fatal(err)
	}
	if b, _ := os.ReadFile(home + "/.face"); string(b) != "png" {
		t.Error("no picture")
	}
	if err := a.update(context.Background(), AccountChange{UserName: "someone", Icon: &pic}); bus.AsError(err).Code != "service_missing" {
		t.Error(err)
	}
}

func TestPolkitAgent(t *testing.T) {
	e := setup(t)
	e.svc.agent.verify = func(_ context.Context, u, cookie, p string) error {
		if u == e.me.Username && cookie == "c1" && p == "right" {
			return nil
		}
		return pam.ErrWrongPassword
	}
	uid, _ := strconv.Atoi(e.me.Uid)
	ids := []identity{{"unix-user", map[string]dbus.Variant{"uid": dbus.MakeVariant(uint32(0))}},
		{"unix-user", map[string]dbus.Variant{"uid": dbus.MakeVariant(uint32(uid))}}}
	begin := func(from *dbus.Conn) chan error {
		done := make(chan error, 1)
		e.root.mu.Lock()
		name := e.root.agent
		e.root.mu.Unlock()
		go func() {
			done <- from.Object(name, agentPath).Call(polkitName+".AuthenticationAgent.BeginAuthentication", 0,
				"org.x.y", "Do it", "", map[string]string{}, "c1", ids).Err
		}()
		return done
	}
	if err := <-begin(e.svc.conn); err == nil {
		t.Error("only polkitd may ask for a password")
	}
	done := begin(e.root.conn)
	if p := e.wait(t, "session.auth_requested"); !strings.Contains(p, `"user":"`+e.me.Username+`"`) || strings.Contains(p, "c1") {
		t.Errorf("%s", p)
	}
	if c := e.ask("session.auth_respond", map[string]any{"id": "1", "password": "no"}, nil); c != "wrong_password" {
		t.Errorf("wrong: %q", c)
	}
	if c := e.ask("session.auth_respond", map[string]any{"id": "1", "password": "right"}, nil); c != "" {
		t.Errorf("right: %q", c)
	}
	if err := <-done; err != nil {
		t.Error(err)
	}
	done = begin(e.root.conn)
	e.wait(t, "session.auth_requested")
	e.ask("session.auth_respond", map[string]any{"id": "2", "cancel": true}, nil)
	if err := <-done; err == nil {
		t.Error("cancelling must refuse")
	}
}

func TestHelperDialog(t *testing.T) {
	for name, x := range map[string]struct {
		out  string
		want error
	}{
		"ok":      {"PAM_PROMPT_ECHO_OFF Password: \nSUCCESS\n", nil},
		"wrong":   {"PAM_PROMPT_ECHO_OFF Password: \nFAILURE\n", pam.ErrWrongPassword},
		"silence": {"", pam.ErrUnavailable},
	} {
		var in strings.Builder
		if err := helperDialog(&in, strings.NewReader(x.out), "cookie", "pw"); err != x.want {
			t.Errorf("%s: %v", name, err)
		}
		if x.out != "" && in.String() != "cookie\npw\n" {
			t.Errorf("%s: sent %q", name, in.String())
		}
	}
}
