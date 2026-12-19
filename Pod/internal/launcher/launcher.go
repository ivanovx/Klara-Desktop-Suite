// Package launcher starts AppImages, each instance in its own cgroup, and
// follows them until the last of their processes is gone.
package launcher

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"

	"golang.org/x/sys/unix"

	"klara/pod/internal/bus"
	"klara/pod/internal/catalog"
)

type Mode string

const (
	ModeFuse    Mode = "fuse"
	ModeExtract Mode = "extract" // --appimage-extract-and-run
)

type Limits struct {
	MemoryMaxMB int `json:"memory_max_mb,omitempty"`
	CPUWeight   int `json:"cpu_weight,omitempty"` // 1…10000, default 100
}

type Options struct {
	Args           []string `json:"args,omitempty"`
	URI            string   `json:"uri,omitempty"`
	WaylandDisplay string   `json:"wayland_display,omitempty"`
	Limits         Limits   `json:"limits,omitzero"`
	Extract        bool     `json:"-"` // do not try FUSE
}

// Instance is one running app.
type Instance struct {
	PackageID  string `json:"package_id"`
	InstanceID string `json:"instance_id"`
	SHA256     string `json:"sha256"`
	Cgroup     string `json:"cgroup"`
	PID        int    `json:"pid"`
	Mode       Mode   `json:"mode"`
	StartedAt  int64  `json:"started_at"`
	Log        string `json:"log"`
}

// Exit describes how an instance ended. Code is nil when it is not known
// (the instance was started by an earlier appd).
type Exit struct {
	Instance
	Code      *int          `json:"exit_code"`
	Signal    string        `json:"signal,omitempty"`
	Requested bool          `json:"requested"` // ended by app.stop
	Tail      string        `json:"-"`         // end of its stderr
	Uptime    time.Duration `json:"-"`
}

type running struct {
	Instance
	stopping bool
	done     chan struct{}
}

type Launcher struct {
	runDir, logDir, stateDir, sock string
	onExit                         func(Exit)

	mu   sync.Mutex
	live map[string]*running

	fuse func(needsLibfuse2 bool) error // replaced in tests
}

func New(runDir, logDir, stateDir, sock string, onExit func(Exit)) (*Launcher, error) {
	for _, d := range []string{runDir, logDir, stateDir} {
		if err := os.MkdirAll(d, 0o700); err != nil {
			return nil, err
		}
	}
	return &Launcher{runDir: runDir, logDir: logDir, stateDir: stateDir, sock: sock, onExit: onExit,
		live: map[string]*running{}, fuse: fuseAvailable}, nil
}

// fuseAvailable says why AppImages cannot be mounted, or nil.
func fuseAvailable(needsLibfuse2 bool) error {
	f, err := os.OpenFile("/dev/fuse", os.O_RDWR, 0)
	if err != nil {
		return err
	}
	f.Close()
	if fusermount() == "" {
		return errors.New("fusermount is not installed")
	}
	if needsLibfuse2 {
		out, _ := exec.Command("/sbin/ldconfig", "-p").Output()
		if !strings.Contains(string(out), "libfuse.so.2") {
			return errors.New("libfuse.so.2 is not installed")
		}
	}
	return nil
}

func fusermount() string {
	for _, n := range []string{"fusermount3", "fusermount"} {
		if p, err := exec.LookPath(n); err == nil {
			return p
		}
	}
	return ""
}

func unmount(dir string) {
	if fm := fusermount(); fm != "" {
		if err := exec.Command(fm, "-u", "-z", dir).Run(); err == nil {
			os.Remove(dir)
		}
	}
}

// terminal is the command that opens a terminal window with a program:
// $KLARA_TERMINAL, or Skal from where appd is installed.
func terminal() []string {
	if t := strings.Fields(os.Getenv("KLARA_TERMINAL")); len(t) > 0 {
		return t
	}
	if self, err := os.Executable(); err == nil {
		p := filepath.Join(filepath.Dir(self), "skal")
		if _, err := os.Stat(p); err == nil {
			return []string{p}
		}
	}
	return []string{"skal"}
}

var socketName = regexp.MustCompile(`^[A-Za-z0-9._-]+$`)

// environment builds the app's environment for the Klara session.
func (l *Launcher) environment(it catalog.Item, iid, wayland string) []string {
	set := map[string]string{
		"TTBUS_SOCK": l.sock, "APP_INSTANCE_ID": iid, "APP_PACKAGE_ID": it.PackageID,
		// This appd started it on purpose; AppImageLauncher-style
		// integration prompts must not get in between.
		"DESKTOPINTEGRATION": "1",
	}
	unset := map[string]bool{}
	if wayland != "" {
		set["WAYLAND_DISPLAY"] = wayland
		set["XDG_SESSION_TYPE"] = "wayland"
		// Klara has no Xwayland: an inherited DISPLAY would open the app on
		// another desktop, and Electron needs to be told to use Wayland.
		unset["DISPLAY"], unset["XAUTHORITY"] = true, true
		set["GDK_BACKEND"] = "wayland"
		set["QT_QPA_PLATFORM"] = "wayland"
		set["ELECTRON_OZONE_PLATFORM_HINT"] = "wayland"
	}
	var env []string
	for _, kv := range os.Environ() {
		k, _, _ := strings.Cut(kv, "=")
		// Variables of an AppImage that started us would confuse this one.
		if _, dup := set[k]; dup || unset[k] || k == "APPIMAGE" || k == "APPDIR" || k == "OWD" || k == "ARGV0" {
			continue
		}
		env = append(env, kv)
	}
	for k, v := range set {
		env = append(env, k+"="+v)
	}
	return env
}

func argument(it catalog.Item, uri string) (string, error) {
	if uri == "" {
		return "", nil
	}
	if path, ok := strings.CutPrefix(uri, "file://"); ok && it.WantsPaths {
		p, err := unescapePath(path)
		if err != nil {
			return "", bus.Errorf("bad_request", "bad uri: %v", err)
		}
		return p, nil
	}
	if !strings.HasPrefix(uri, "/") && !regexp.MustCompile(`^[A-Za-z][A-Za-z0-9+.-]*:`).MatchString(uri) {
		return "", bus.Errorf("bad_request", "uri must be an absolute path or have a scheme")
	}
	return uri, nil
}

// Launch starts an instance. It returns once the app's cgroup exists.
func (l *Launcher) Launch(it catalog.Item, o Options) (Instance, error) {
	if o.WaylandDisplay != "" && !socketName.MatchString(o.WaylandDisplay) {
		return Instance{}, bus.Errorf("bad_request", "bad wayland_display")
	}
	if o.Limits.MemoryMaxMB < 0 || o.Limits.CPUWeight < 0 || o.Limits.CPUWeight > 10000 {
		return Instance{}, bus.Errorf("bad_request", "bad limits")
	}
	arg, err := argument(it, o.URI)
	if err != nil {
		return Instance{}, err
	}
	args := slices.Clone(o.Args)
	if arg != "" {
		args = append(args, arg)
	}
	mode := ModeFuse
	if o.Extract {
		mode = ModeExtract
	} else if err := l.fuse(it.NeedsLibfuse2); err != nil {
		log.Printf("%s: no FUSE (%v), extracting instead", it.PackageID, err)
		mode = ModeExtract
	}
	return l.start(it, o, args, mode)
}

func (l *Launcher) start(it catalog.Item, o Options, args []string, mode Mode) (Instance, error) {
	var id [5]byte
	rand.Read(id[:])
	iid := hex.EncodeToString(id[:])
	unit := fmt.Sprintf("app-klara.pod-%s-%s.scope", it.PackageID, iid)

	var argv []string
	if it.Terminal {
		term := terminal()
		if _, err := exec.LookPath(term[0]); err != nil {
			return Instance{}, bus.Errorf("no_terminal", "%s needs a terminal and %s is not installed", it.Name, term[0])
		}
		argv = term
	}
	argv = append(argv, it.FilePath)
	env := l.environment(it, iid, o.WaylandDisplay)
	run := filepath.Join(l.runDir, iid)
	if mode == ModeExtract {
		if err := os.Mkdir(run, 0o700); err != nil {
			return Instance{}, err
		}
		argv = append(argv, "--appimage-extract-and-run")
		env = append(env, "TMPDIR="+run) // where the runtime extracts to
	}
	argv = append(argv, args...)

	// The scope holds every process of the app, however it forks.
	scope := []string{"--user", "--scope", "--quiet", "--collect", "--slice=app.slice", "--unit=" + unit, "--description=" + it.Name}
	if o.Limits.CPUWeight > 0 {
		scope = append(scope, "-p", "CPUWeight="+strconv.Itoa(o.Limits.CPUWeight))
	}
	if o.Limits.MemoryMaxMB > 0 {
		scope = append(scope, "-p", fmt.Sprintf("MemoryMax=%dM", o.Limits.MemoryMaxMB))
	}
	fail := func(err error) (Instance, error) {
		os.RemoveAll(run)
		return Instance{}, err
	}
	logPath, logFile, err := l.openLog(it.PackageID, iid)
	if err != nil {
		return fail(err)
	}
	defer logFile.Close()
	// systemd-run replaces itself with the app, so the pid stays the same.
	cmd := exec.Command("systemd-run", append(append(scope, "--"), argv...)...)
	cmd.Env, cmd.Stdout, cmd.Stderr = env, logFile, logFile
	cmd.Dir, _ = os.UserHomeDir()
	cmd.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
	if err := cmd.Start(); err != nil {
		return fail(bus.Errorf("exec_failed", "%v", err))
	}
	exited := make(chan struct{})
	go func() { cmd.Wait(); close(exited) }()

	inst := Instance{PackageID: it.PackageID, InstanceID: iid, SHA256: it.SHA256, PID: cmd.Process.Pid,
		Mode: mode, StartedAt: time.Now().Unix(), Log: logPath}
	gone := func() bool {
		select {
		case <-exited:
			return true
		default:
			return false
		}
	}
	until(10*time.Second, func() bool {
		if cg := cgroupOf(inst.PID); strings.HasSuffix(cg, "/"+unit) {
			inst.Cgroup = cg
		}
		return inst.Cgroup != "" || gone()
	})
	if inst.Cgroup == "" && !gone() {
		cmd.Process.Kill()
		<-exited
		return fail(bus.Errorf("cgroup_unavailable", "systemd did not create a scope for %s", it.Name))
	}
	r := &running{Instance: inst, done: make(chan struct{})}
	l.mu.Lock()
	l.live[iid] = r
	l.mu.Unlock()
	l.saveState(inst)
	go func() {
		<-exited
		st := cmd.ProcessState
		code := st.ExitCode()
		e := Exit{Code: &code}
		if ws, ok := st.Sys().(syscall.WaitStatus); ok && ws.Signaled() {
			code = 128 + int(ws.Signal())
			e.Signal = unix.SignalName(ws.Signal())
		}
		l.finish(r, e)
	}()
	return inst, nil
}

// finish waits for the rest of the app's processes, cleans up and reports.
func (l *Launcher) finish(r *running, e Exit) {
	if r.Cgroup != "" {
		waitCgroupEmpty(r.Cgroup)
	}
	os.RemoveAll(filepath.Join(l.runDir, r.InstanceID))
	cleanDeadMounts()
	os.Remove(l.statePath(r.InstanceID))
	l.mu.Lock()
	delete(l.live, r.InstanceID)
	e.Requested = r.stopping
	l.mu.Unlock()
	e.Instance = r.Instance
	e.Tail = tail(r.Log, 4096)
	e.Uptime = time.Since(time.Unix(r.StartedAt, 0))
	close(r.done)
	l.onExit(e)
}

// Stop ends an instance: SIGTERM, up to three seconds, then SIGKILL for
// everything left in the cgroup.
func (l *Launcher) Stop(ctx context.Context, iid string, force bool) error {
	l.mu.Lock()
	r := l.live[iid]
	if r != nil {
		r.stopping = true
	}
	l.mu.Unlock()
	if r == nil {
		return bus.Errorf("not_running", "no such instance")
	}
	if r.Cgroup == "" {
		return nil // it ended before it had a cgroup; finish is on its way
	}
	if !force {
		for _, p := range cgroupPids(r.Cgroup) {
			// The mount must outlive the app that runs from it; its server
			// leaves by itself afterwards.
			if !servesFuse(p) {
				signalPid(p, r.Cgroup, unix.SIGTERM)
			}
		}
		select {
		case <-r.done:
			return nil
		case <-time.After(3 * time.Second):
		case <-ctx.Done():
			return ctx.Err()
		}
	}
	killCgroup(r.Cgroup)
	select {
	case <-r.done:
		return nil
	case <-time.After(5 * time.Second):
		return bus.Errorf("stop_failed", "the app did not end")
	}
}

// Instances lists what runs now, of one package or (with "") of all.
func (l *Launcher) Instances(pkg string) []Instance {
	l.mu.Lock()
	defer l.mu.Unlock()
	out := []Instance{}
	for _, r := range l.live {
		if pkg == "" || r.PackageID == pkg {
			out = append(out, r.Instance)
		}
	}
	slices.SortFunc(out, func(a, b Instance) int { return strings.Compare(a.InstanceID, b.InstanceID) })
	return out
}

// ── state across restarts of appd ──────────────────────────────────────────

func (l *Launcher) statePath(iid string) string { return filepath.Join(l.stateDir, iid+".json") }

func (l *Launcher) saveState(i Instance) {
	b, _ := json.Marshal(i)
	if err := os.WriteFile(l.statePath(i.InstanceID), b, 0o600); err != nil {
		log.Printf("state: %v", err)
	}
}

// Recover adopts apps that outlived a previous appd and removes what dead
// ones left behind. Call once, before serving.
func (l *Launcher) Recover() {
	files, _ := filepath.Glob(filepath.Join(l.stateDir, "*.json"))
	for _, f := range files {
		var i Instance
		b, _ := os.ReadFile(f)
		if json.Unmarshal(b, &i) != nil || l.statePath(i.InstanceID) != f ||
			i.Cgroup == "" || !cgroupPopulated(i.Cgroup) {
			os.Remove(f)
			continue
		}
		r := &running{Instance: i, done: make(chan struct{})}
		l.live[i.InstanceID] = r
		go func() {
			if cgroupOf(i.PID) == i.Cgroup {
				waitPid(i.PID)
			}
			l.finish(r, Exit{})
		}()
	}
	dirs, _ := os.ReadDir(l.runDir)
	for _, d := range dirs {
		l.mu.Lock()
		_, alive := l.live[d.Name()]
		l.mu.Unlock()
		if !alive {
			os.RemoveAll(filepath.Join(l.runDir, d.Name()))
		}
	}
	cleanDeadMounts()
}

// ── logs ───────────────────────────────────────────────────────────────────

const keepLogs = 5

func (l *Launcher) openLog(pkg, iid string) (string, *os.File, error) {
	dir := filepath.Join(l.logDir, pkg)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return "", nil, err
	}
	old, _ := filepath.Glob(filepath.Join(dir, "*.log"))
	slices.Sort(old) // names start with the time
	for len(old) >= keepLogs {
		os.Remove(old[0])
		old = old[1:]
	}
	p := filepath.Join(dir, time.Now().Format("20060102-150405.000")+"-"+iid+".log")
	f, err := os.OpenFile(p, os.O_CREATE|os.O_WRONLY|os.O_APPEND|os.O_EXCL, 0o600)
	return p, f, err
}

func tail(path string, n int64) string {
	f, err := os.Open(path)
	if err != nil {
		return ""
	}
	defer f.Close()
	if fi, err := f.Stat(); err == nil && fi.Size() > n {
		f.Seek(-n, 2)
	}
	b := make([]byte, n)
	k, _ := f.Read(b)
	return strings.TrimSpace(strings.ToValidUTF8(string(b[:k]), "�"))
}
