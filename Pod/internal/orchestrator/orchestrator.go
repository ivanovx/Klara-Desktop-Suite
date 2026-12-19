// Package orchestrator is appd: it serves app.* on the bus and publishes
// the state of the catalog and of running apps.
package orchestrator

import (
	"context"
	"encoding/json"
	"log"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"time"

	"klara/pod/internal/appimage"
	"klara/pod/internal/bus"
	"klara/pod/internal/catalog"
	"klara/pod/internal/launcher"
)

type Config struct {
	AppsDir    string   // ~/Applications
	SystemDirs []string // /opt/ShellApps
	CacheDir   string   // ~/.cache/shell
	RuntimeDir string   // $XDG_RUNTIME_DIR/shell
	Socket     string
}

// AppItem is a catalog item with its live state.
type AppItem struct {
	catalog.Item
	IsRunning      bool                `json:"is_running"`
	RunningWindows []int64             `json:"running_windows"`
	Instances      []launcher.Instance `json:"instances"`
}

type window struct{ pkg, instance string }

type Service struct {
	cat *catalog.Catalog
	run *launcher.Launcher
	cfg Config

	mu      sync.Mutex
	client  *bus.Client
	windows map[int64]window
	opts    map[string]launcher.Options // per instance, to retry
	early   map[string]launcher.Exit    // ended before launch() announced them
	known   map[string]bool             // announced instances
}

func New(cfg Config) (*Service, error) {
	s := &Service{cfg: cfg, windows: map[int64]window{}, opts: map[string]launcher.Options{},
		early: map[string]launcher.Exit{}, known: map[string]bool{}}
	var err error
	if s.run, err = launcher.New(filepath.Join(cfg.CacheDir, "run"), filepath.Join(cfg.CacheDir, "logs"),
		filepath.Join(cfg.RuntimeDir, "instances"), cfg.Socket, s.exited); err != nil {
		return nil, err
	}
	s.cat, err = catalog.New(cfg.AppsDir, cfg.SystemDirs, filepath.Join(cfg.CacheDir, "apps"), s.catalogChanged)
	return s, err
}

// Run serves until ctx ends, reconnecting whenever the bus goes away. Apps
// keep running across both.
func (s *Service) Run(ctx context.Context) error {
	s.mu.Lock()
	s.run.Recover()
	for _, i := range s.run.Instances("") {
		s.known[i.InstanceID] = true
	}
	s.mu.Unlock()
	watch := make(chan error, 1)
	go func() { watch <- s.cat.Watch(ctx) }()
	for {
		err := s.session(ctx, watch)
		if ctx.Err() != nil {
			return nil
		}
		if e := bus.AsError(err); e.Code == "offer_taken" || e.Code == "watch_failed" {
			return err
		}
		log.Printf("bus: %v, retrying", err)
		select {
		case <-ctx.Done():
			return nil
		case <-time.After(time.Second):
		}
	}
}

func (s *Service) session(ctx context.Context, watch <-chan error) error {
	c, err := bus.Dial(s.cfg.Socket, s.notice, s.request)
	if err != nil {
		return err
	}
	defer c.Close()
	if err := c.Subscribe(ctx, "window.opened", "window.closed"); err != nil {
		return err
	}
	if err := c.Offer(ctx, "app.list", "app.install", "app.launch", "app.stop", "app.uninstall"); err != nil {
		return err
	}
	s.mu.Lock()
	s.client = c
	s.mu.Unlock()
	defer func() { s.mu.Lock(); s.client = nil; s.mu.Unlock() }()
	for _, i := range s.run.Instances("") { // a new bus does not know them
		s.publish("app.bound", i)
	}
	s.publish("catalog.ready", struct{}{}) // shells re-read app.list
	log.Printf("serving on %s", s.cfg.Socket)
	select {
	case <-ctx.Done():
		return nil
	case <-c.Done():
		return bus.ErrClosed
	case err := <-watch:
		return bus.Errorf("watch_failed", "%v", err)
	}
}

func (s *Service) publish(topic string, v any) {
	s.mu.Lock()
	c := s.client
	s.mu.Unlock()
	if c == nil {
		return // whoever connects next reads app.list
	}
	if err := c.Notice(topic, v); err != nil {
		log.Printf("notice %s: %v", topic, err)
	}
}

func (s *Service) catalogChanged(e catalog.Event) {
	switch e.Kind {
	case "invalid":
		log.Printf("%s: %v", e.Item.FileName, e.Err)
		be := bus.AsError(e.Err)
		s.publish("catalog.app_invalid", map[string]string{"file_path": e.Item.FilePath, "reason": be.Code, "detail": be.Message})
	case "removed":
		s.publish("catalog.app_removed", map[string]string{"package_id": e.Item.PackageID})
	default:
		log.Printf("%s %s %s", e.Kind, e.Item.PackageID, e.Item.Version)
		s.publish("catalog.app_"+e.Kind, s.item(e.Item))
	}
}

func (s *Service) item(it catalog.Item) AppItem {
	out := AppItem{Item: it, RunningWindows: []int64{}, Instances: s.run.Instances(it.PackageID)}
	out.IsRunning = len(out.Instances) > 0
	s.mu.Lock()
	for id, w := range s.windows {
		if w.pkg == it.PackageID {
			out.RunningWindows = append(out.RunningWindows, id)
		}
	}
	s.mu.Unlock()
	slices.Sort(out.RunningWindows)
	return out
}

func (s *Service) notice(m *bus.Message) {
	var w struct {
		WindowID   int64  `json:"window_id"`
		PackageID  string `json:"package_id"`
		InstanceID string `json:"instance_id"`
	}
	if json.Unmarshal(m.Payload, &w) != nil {
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if m.Topic == "window.opened" && w.PackageID != "" {
		s.windows[w.WindowID] = window{w.PackageID, w.InstanceID}
	} else if m.Topic == "window.closed" {
		delete(s.windows, w.WindowID)
	}
}

func (s *Service) request(ctx context.Context, m *bus.Message) (any, error) {
	var p struct {
		PackageID  string `json:"package_id"`
		InstanceID string `json:"instance_id"`
		SourcePath string `json:"source_path"`
		Replace    bool   `json:"replace"`
		Force      bool   `json:"force"`
		launcher.Options
	}
	if len(m.Payload) > 0 {
		if err := json.Unmarshal(m.Payload, &p); err != nil {
			return nil, bus.Errorf("bad_request", "%v", err)
		}
	}
	switch m.Topic {
	case "app.list":
		items := []AppItem{}
		for _, it := range s.cat.List() {
			items = append(items, s.item(it))
		}
		return map[string]any{"apps": items}, nil

	case "app.install":
		var id string
		it, err := s.cat.Install(ctx, p.SourcePath, p.Replace, func(m appimage.Metadata, done, total int64) {
			id = m.PackageID
			s.publish("app.installing", map[string]any{"package_id": id, "name": m.Name, "done": done, "total": total})
		})
		if id != "" { // whatever came of it
			s.publish("app.install_finished", map[string]any{"package_id": id, "ok": err == nil})
		}
		if err != nil {
			return nil, err
		}
		return s.item(it), nil

	case "app.launch":
		it, ok := s.cat.Get(p.PackageID)
		if !ok {
			return nil, bus.Errorf("not_found", "%s is not installed", p.PackageID)
		}
		i, err := s.launch(it, p.Options)
		if err != nil {
			return nil, err
		}
		return map[string]string{"instance_id": i.InstanceID, "cgroup": i.Cgroup}, nil

	case "app.stop":
		return struct{}{}, s.stop(ctx, p.PackageID, p.InstanceID, p.Force)

	case "app.uninstall":
		if _, ok := s.cat.Get(p.PackageID); !ok {
			return nil, bus.Errorf("not_found", "%s is not installed", p.PackageID)
		}
		if len(s.run.Instances(p.PackageID)) > 0 {
			if err := s.stop(ctx, p.PackageID, "", p.Force); err != nil {
				return nil, err
			}
		}
		return struct{}{}, s.cat.Uninstall(ctx, p.PackageID)
	}
	return nil, bus.Errorf("bad_request", "unknown command %s", m.Topic)
}

func (s *Service) launch(it catalog.Item, o launcher.Options) (launcher.Instance, error) {
	s.publish("app.starting", map[string]string{"package_id": it.PackageID})
	i, err := s.run.Launch(it, o)
	if err != nil {
		e := bus.AsError(err)
		s.publish("app.launch_failed", map[string]string{"package_id": it.PackageID, "reason": e.Code, "detail": e.Message})
		return i, err
	}
	s.mu.Lock()
	s.opts[i.InstanceID] = o
	s.mu.Unlock()
	// Who this cgroup is: for the bus ACL and the compositor.
	s.publish("app.bound", i)
	// A very short-lived app may have ended already; announce in order.
	s.mu.Lock()
	s.known[i.InstanceID] = true
	e, ended := s.early[i.InstanceID]
	delete(s.early, i.InstanceID)
	s.mu.Unlock()
	if ended {
		s.report(e)
	}
	return i, nil
}

func (s *Service) exited(e launcher.Exit) {
	s.mu.Lock()
	if !s.known[e.InstanceID] {
		s.early[e.InstanceID] = e
		s.mu.Unlock()
		return
	}
	s.mu.Unlock()
	s.report(e)
}

// quickFailure: an app that fails this soon, without a window, did not start.
const quickFailure = 15 * time.Second

func (s *Service) report(e launcher.Exit) {
	s.mu.Lock()
	hadWindow := false
	for id, w := range s.windows {
		if w.instance == e.InstanceID {
			hadWindow = true
			delete(s.windows, id)
		}
	}
	opts, canRetry := s.opts[e.InstanceID]
	delete(s.opts, e.InstanceID)
	delete(s.known, e.InstanceID)
	s.mu.Unlock()
	failed := e.Code != nil && *e.Code != 0 && !e.Requested && !hadWindow && e.Uptime < quickFailure
	log.Printf("%s/%s exited (code %s)", e.PackageID, e.InstanceID, codeText(e.Code))
	if failed {
		reason := "exited"
		if e.Mode == launcher.ModeFuse && mountFailed(e.Tail) {
			reason = "fuse_unavailable"
			// The check said FUSE works, the runtime disagrees: extract, once.
			if it, ok := s.cat.Get(e.PackageID); ok && canRetry {
				s.publish("app.exited", e)
				opts.Extract = true
				log.Printf("%s: mounting failed, extracting instead", e.PackageID)
				s.launch(it, opts) // reports its own failure
				return
			}
		}
		s.publish("app.launch_failed", map[string]any{"package_id": e.PackageID, "instance_id": e.InstanceID,
			"reason": reason, "detail": e.Tail, "exit_code": e.Code, "log": e.Log})
	}
	s.publish("app.exited", e)
}

// mountFailed recognises the AppImage runtimes' own messages, not just any
// mention of FUSE by the app.
func mountFailed(log string) bool {
	for _, m := range []string{"AppImages require FUSE", "Cannot mount AppImage", "libfuse.so.2", "fusermount"} {
		if strings.Contains(log, m) {
			return true
		}
	}
	return false
}

func codeText(c *int) string {
	if c == nil {
		return "unknown"
	}
	b, _ := json.Marshal(*c)
	return string(b)
}

func (s *Service) stop(ctx context.Context, pkg, iid string, force bool) error {
	var ids []string
	for _, i := range s.run.Instances(pkg) {
		if iid == "" || i.InstanceID == iid {
			ids = append(ids, i.InstanceID)
		}
	}
	if pkg == "" || len(ids) == 0 {
		return bus.Errorf("not_running", "%s is not running", pkg)
	}
	errs := make(chan error, len(ids))
	for _, id := range ids {
		go func() { errs <- s.run.Stop(ctx, id, force) }()
	}
	var first error
	for range ids {
		if err := <-errs; err != nil && bus.AsError(err).Code != "not_running" && first == nil {
			first = err
		}
	}
	return first
}
