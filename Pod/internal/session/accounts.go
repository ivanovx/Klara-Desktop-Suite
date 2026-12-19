package session

import (
	"bufio"
	"context"
	"errors"
	"os"
	"os/user"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"

	"github.com/godbus/dbus/v5"

	"klara/pod/internal/bus"
	"klara/pod/internal/pam"
)

// Account is a person who can log in.
type Account struct {
	UID       int64  `json:"uid"`
	UserName  string `json:"user_name"`
	RealName  string `json:"real_name"`
	Icon      string `json:"icon,omitempty"` // absolute path
	Admin     bool   `json:"admin"`
	Me        bool   `json:"me"`
	AutoLogin bool   `json:"auto_login"`
	LoggedIn  bool   `json:"logged_in"`
}

const (
	accountsName  = "org.freedesktop.Accounts"
	accountsIface = accountsName
	userIface     = accountsName + ".User"
)

// accounts changes users through AccountsService, which runs as root and
// asks polkit (and so our own password dialog) before it does anything.
// Nothing here has privileges of its own. Without the service the list still
// works, from /etc/passwd.
type accounts struct {
	conn   *dbus.Conn // system bus, may be nil
	passwd string
	me     int
	home   string
	check  func(user, password string) error
}

var userName = regexp.MustCompile(`^[a-z_][a-z0-9_-]{0,31}$`)

func (a *accounts) object() dbus.BusObject {
	return a.conn.Object(accountsName, "/org/freedesktop/Accounts")
}

// call runs a method that may have to wait for the person to authenticate.
func call(ctx context.Context, o dbus.BusObject, method string, out any, args ...any) error {
	c := o.CallWithContext(ctx, method, dbus.FlagAllowInteractiveAuthorization, args...)
	if c.Err == nil && out != nil {
		c.Err = c.Store(out)
	}
	return dbusError(c.Err)
}

func dbusError(err error) error {
	var e dbus.Error
	if !errors.As(err, &e) {
		if err == nil {
			return nil
		}
		return bus.Errorf("internal", "%v", err)
	}
	msg := e.Error()
	switch {
	case strings.HasSuffix(e.Name, ".ServiceUnknown"), strings.HasSuffix(e.Name, ".NameHasNoOwner"), strings.HasSuffix(e.Name, ".NoSuchUnit"):
		return bus.Errorf("service_missing", "The system service for this is not installed.")
	case strings.HasSuffix(e.Name, "PermissionDenied"), strings.HasSuffix(e.Name, ".AccessDenied"),
		strings.HasSuffix(e.Name, "InteractiveAuthorizationRequired"), strings.Contains(e.Name, "NotAuthorized"):
		return bus.Errorf("denied", "You are not allowed to do this.")
	case strings.HasSuffix(e.Name, "UserExists"):
		return bus.Errorf("exists", "An account with this name already exists.")
	}
	return bus.Errorf("failed", "%s", msg)
}

// service reports whether AccountsService can be reached (started if needed).
func (a *accounts) service() bool {
	if a.conn == nil {
		return false
	}
	_, err := a.object().GetProperty(accountsIface + ".DaemonVersion")
	return err == nil
}

func (a *accounts) list(ctx context.Context) ([]Account, error) {
	byName := map[string]Account{}
	for _, u := range a.fromPasswd() {
		byName[u.UserName] = u
	}
	if a.service() {
		var paths []dbus.ObjectPath
		if err := call(ctx, a.object(), accountsIface+".ListCachedUsers", &paths); err != nil {
			return nil, err
		}
		// Ask for our own even if it has never logged in through a greeter.
		var mine dbus.ObjectPath
		if call(ctx, a.object(), accountsIface+".FindUserById", &mine, int64(a.me)) == nil && !slices.Contains(paths, mine) {
			paths = append(paths, mine)
		}
		for _, p := range paths {
			if u, ok := a.read(ctx, p); ok {
				byName[u.UserName] = u
			}
		}
	}
	out := make([]Account, 0, len(byName))
	for _, u := range byName {
		out = append(out, u)
	}
	slices.SortFunc(out, func(x, y Account) int {
		if x.Me != y.Me { // me first, like System Settings
			if x.Me {
				return -1
			}
			return 1
		}
		return strings.Compare(x.UserName, y.UserName)
	})
	return out, nil
}

func (a *accounts) read(ctx context.Context, p dbus.ObjectPath) (Account, bool) {
	var m map[string]dbus.Variant
	o := a.conn.Object(accountsName, p)
	if o.CallWithContext(ctx, "org.freedesktop.DBus.Properties.GetAll", 0, userIface).Store(&m) != nil {
		return Account{}, false
	}
	str := func(k string) string { s, _ := m[k].Value().(string); return s }
	flag := func(k string) bool { b, _ := m[k].Value().(bool); return b }
	uid, _ := m["Uid"].Value().(uint64)
	kind, _ := m["AccountType"].Value().(int32)
	if flag("SystemAccount") || str("UserName") == "" {
		return Account{}, false
	}
	return Account{UID: int64(uid), UserName: str("UserName"), RealName: cmpOr(str("RealName"), str("UserName")),
		Icon: existing(str("IconFile"), a.face(int(uid))), Admin: kind == 1, Me: int(uid) == a.me, AutoLogin: flag("AutomaticLogin"),
		LoggedIn: loggedIn(int(uid))}, true
}

func cmpOr(a, b string) string {
	if strings.TrimSpace(a) == "" {
		return b
	}
	return a
}

func existing(paths ...string) string {
	for _, p := range paths {
		if fi, err := os.Stat(p); p != "" && err == nil && fi.Mode().IsRegular() && fi.Size() > 0 {
			return p
		}
	}
	return ""
}

func (a *accounts) face(uid int) string {
	if uid == a.me {
		return filepath.Join(a.home, ".face")
	}
	return ""
}

func loggedIn(uid int) bool { return pathExists("/run/user/" + strconv.Itoa(uid)) }

func pathExists(p string) bool { _, err := os.Stat(p); return err == nil }

// fromPasswd lists regular users; admins are members of the usual groups.
func (a *accounts) fromPasswd() (out []Account) {
	f, err := os.Open(a.passwd)
	if err != nil {
		return nil
	}
	defer f.Close()
	for sc := bufio.NewScanner(f); sc.Scan(); {
		p := strings.Split(sc.Text(), ":")
		if len(p) < 7 {
			continue
		}
		uid, err := strconv.Atoi(p[2])
		shell := filepath.Base(p[6])
		if err != nil || uid < 1000 || uid >= 60000 || shell == "nologin" || shell == "false" {
			continue
		}
		real, _, _ := strings.Cut(p[4], ",")
		out = append(out, Account{UID: int64(uid), UserName: p[0], RealName: cmpOr(real, p[0]),
			Icon:  existing("/var/lib/AccountsService/icons/"+p[0], a.face(uid)),
			Admin: inAdminGroup(p[0]), Me: uid == a.me, LoggedIn: loggedIn(uid)})
	}
	return out
}

func inAdminGroup(name string) bool {
	u, err := user.Lookup(name)
	if err != nil {
		return false
	}
	ids, _ := u.GroupIds()
	for _, g := range []string{"sudo", "wheel", "admin"} {
		if gr, err := user.LookupGroup(g); err == nil && slices.Contains(ids, gr.Gid) {
			return true
		}
	}
	return false
}

// find returns the account and its object, which needs the service.
func (a *accounts) find(ctx context.Context, name string) (Account, dbus.BusObject, error) {
	if !a.service() {
		return Account{}, nil, bus.Errorf("service_missing", "Accounts can be changed once the “accountsservice” package is installed.")
	}
	var p dbus.ObjectPath
	if err := call(ctx, a.object(), accountsIface+".FindUserByName", &p, name); err != nil {
		return Account{}, nil, bus.Errorf("not_found", "There is no account “%s”.", name)
	}
	u, ok := a.read(ctx, p)
	if !ok {
		return Account{}, nil, bus.Errorf("not_found", "There is no account “%s”.", name)
	}
	return u, a.conn.Object(accountsName, p), nil
}

// AccountChange holds what to change; nil fields stay.
type AccountChange struct {
	UserName  string  `json:"user_name"`
	RealName  *string `json:"real_name"`
	Icon      *string `json:"icon"`
	Admin     *bool   `json:"admin"`
	AutoLogin *bool   `json:"auto_login"`
}

func (a *accounts) update(ctx context.Context, c AccountChange) error {
	if c.RealName != nil {
		if err := checkRealName(*c.RealName); err != nil {
			return err
		}
	}
	if c.Icon != nil && !a.service() {
		return a.ownFace(c.UserName, *c.Icon)
	}
	u, o, err := a.find(ctx, c.UserName)
	if err != nil {
		return err
	}
	if c.Admin != nil && !*c.Admin && u.Admin {
		if err := a.otherAdmin(ctx, u); err != nil {
			return err
		}
	}
	if c.RealName != nil {
		err = call(ctx, o, userIface+".SetRealName", nil, strings.TrimSpace(*c.RealName))
	}
	if err == nil && c.Icon != nil {
		err = call(ctx, o, userIface+".SetIconFile", nil, *c.Icon)
	}
	if err == nil && c.Admin != nil {
		err = call(ctx, o, userIface+".SetAccountType", nil, accountType(*c.Admin))
	}
	if err == nil && c.AutoLogin != nil {
		err = call(ctx, o, userIface+".SetAutomaticLogin", nil, *c.AutoLogin)
	}
	return err
}

func accountType(admin bool) int32 {
	if admin {
		return 1
	}
	return 0
}

// ownFace stores my picture where every greeter looks for it.
func (a *accounts) ownFace(name, icon string) error {
	me, err := user.LookupId(strconv.Itoa(a.me))
	if err != nil || me.Username != name {
		return bus.Errorf("service_missing", "Other accounts can be changed once the “accountsservice” package is installed.")
	}
	const limit = 8 << 20
	fi, err := os.Stat(icon)
	if err != nil || !fi.Mode().IsRegular() || fi.Size() > limit {
		return bus.Errorf("bad_picture", "This picture cannot be used.")
	}
	b, err := os.ReadFile(icon)
	if err != nil {
		return bus.Errorf("bad_picture", "This picture cannot be used.")
	}
	tmp := a.face(a.me) + ".new"
	if err := os.WriteFile(tmp, b, 0o644); err != nil {
		return err
	}
	return os.Rename(tmp, a.face(a.me))
}

func checkRealName(s string) error {
	if s = strings.TrimSpace(s); s == "" || len(s) > 200 || strings.ContainsAny(s, ":,\n\r\x00") {
		return bus.Errorf("bad_name", "This name cannot be used.")
	}
	return nil
}

func checkPassword(p string) error {
	if len([]rune(p)) < 4 || strings.ContainsAny(p, "\x00\n\r") {
		return bus.Errorf("bad_password", "The password must have at least four characters.")
	}
	return nil
}

// otherAdmin refuses to take away the last administrator.
func (a *accounts) otherAdmin(ctx context.Context, u Account) error {
	all, err := a.list(ctx)
	if err != nil {
		return err
	}
	for _, x := range all {
		if x.Admin && x.UID != u.UID {
			return nil
		}
	}
	return bus.Errorf("last_admin", "“%s” is the only administrator.", u.RealName)
}

// setPassword changes a password. Your own needs the old one.
func (a *accounts) setPassword(ctx context.Context, name, old, password string) error {
	if err := checkPassword(password); err != nil {
		return err
	}
	u, o, err := a.find(ctx, name)
	if err != nil {
		return err
	}
	if u.Me {
		if err := a.check(u.UserName, old); err != nil {
			return err
		}
	}
	h, err := pam.Hash(password)
	if err != nil {
		return err
	}
	return call(ctx, o, userIface+".SetPassword", nil, h, "")
}

func (a *accounts) create(ctx context.Context, name, realName, password string, admin bool) error {
	if !userName.MatchString(name) {
		return bus.Errorf("bad_name", "An account name starts with a letter and has only a–z, 0–9, “-” and “_”.")
	}
	if err := checkRealName(realName); err != nil {
		return err
	}
	if err := checkPassword(password); err != nil {
		return err
	}
	if !a.service() {
		return bus.Errorf("service_missing", "Accounts can be added once the “accountsservice” package is installed.")
	}
	if _, err := user.Lookup(name); err == nil {
		return bus.Errorf("exists", "An account “%s” already exists.", name)
	}
	h, err := pam.Hash(password)
	if err != nil {
		return err
	}
	var p dbus.ObjectPath
	if err := call(ctx, a.object(), accountsIface+".CreateUser", &p, name, strings.TrimSpace(realName), accountType(admin)); err != nil {
		return err
	}
	if err := call(ctx, a.conn.Object(accountsName, p), userIface+".SetPassword", nil, h, ""); err != nil {
		// The account exists but nobody can log in to it.
		return bus.Errorf("no_password", "The account was added, but its password could not be set: %s", bus.AsError(err).Message)
	}
	return nil
}

func (a *accounts) remove(ctx context.Context, name string, files bool) error {
	u, _, err := a.find(ctx, name)
	if err != nil {
		return err
	}
	switch {
	case u.Me:
		return bus.Errorf("own_account", "You cannot delete the account you are using.")
	case u.LoggedIn:
		return bus.Errorf("logged_in", "“%s” is logged in. Log out of that account first.", u.RealName)
	case u.Admin:
		if err := a.otherAdmin(ctx, u); err != nil {
			return err
		}
	}
	return call(ctx, a.object(), accountsIface+".DeleteUser", nil, u.UID, files)
}
