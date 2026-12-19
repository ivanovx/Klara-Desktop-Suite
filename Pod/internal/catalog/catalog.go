// Package catalog indexes the AppImages in the application folders.
package catalog

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"log"
	"maps"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"time"

	"golang.org/x/sys/unix"

	"klara/pod/internal/appimage"
	"klara/pod/internal/bus"
)

// Item is an installed app (AppCatalogItem).
type Item struct {
	appimage.Metadata
	FileName    string `json:"file_name"`
	FilePath    string `json:"file_path"`
	SHA256      string `json:"sha256"`
	Size        int64  `json:"size"`
	IconPath    string `json:"icon_path,omitempty"`
	InstalledAt int64  `json:"installed_at"`
	MTimeNS     int64  `json:"mtime_ns"`
	Rules       int    `json:"rules"`
}

// rules goes up when the same file gives other metadata than before; what
// an older appd read is then read again.
const rules = 2

// Event is a change of the catalog: "registered", "updated", "removed" or
// "invalid" (a file that looks like an app but cannot be one).
type Event struct {
	Kind string
	Item Item
	Err  error
}

type Catalog struct {
	user   string   // writable folder apps are installed to
	dirs   []string // all folders, user first
	cache  string
	notify func(Event)

	scan sync.Mutex // one reconcile / install at a time

	mu      sync.Mutex
	byPath  map[string]Item // every valid file
	apps    map[string]Item // the one shown per package id
	invalid map[string]int64
}

func New(userDir string, systemDirs []string, cacheDir string, notify func(Event)) (*Catalog, error) {
	c := &Catalog{user: userDir, dirs: append([]string{userDir}, systemDirs...), cache: cacheDir, notify: notify,
		byPath: map[string]Item{}, apps: map[string]Item{}, invalid: map[string]int64{}}
	for _, d := range []string{userDir, cacheDir} {
		if err := os.MkdirAll(d, 0o755); err != nil {
			return nil, err
		}
	}
	if b, err := os.ReadFile(c.index()); err == nil {
		var items []Item
		if json.Unmarshal(b, &items) == nil {
			for _, it := range items {
				c.byPath[it.FilePath] = it
			}
		}
	}
	return c, nil
}

func (c *Catalog) index() string { return filepath.Join(c.cache, "index.json") }

func (c *Catalog) List() []Item {
	c.mu.Lock()
	defer c.mu.Unlock()
	out := slices.Collect(maps.Values(c.apps))
	slices.SortFunc(out, func(a, b Item) int { return strings.Compare(strings.ToLower(a.Name), strings.ToLower(b.Name)) })
	return out
}

func (c *Catalog) Get(id string) (Item, bool) {
	c.mu.Lock()
	defer c.mu.Unlock()
	it, ok := c.apps[id]
	return it, ok
}

func isAppImage(name string) bool {
	return strings.HasSuffix(strings.ToLower(name), ".appimage") && !strings.HasPrefix(name, ".")
}

// Reconcile makes the catalog match the folders and reports differences.
func (c *Catalog) Reconcile(ctx context.Context) {
	c.scan.Lock()
	defer c.scan.Unlock()
	c.reconcile(ctx)
}

func (c *Catalog) reconcile(ctx context.Context) {
	found := map[string]Item{}
	seenInvalid := map[string]int64{}
	var events []Event
	for _, dir := range c.dirs {
		entries, err := os.ReadDir(dir)
		if err != nil && !errors.Is(err, fs.ErrNotExist) {
			log.Printf("%s: %v", dir, err)
		}
		for _, e := range entries {
			if !isAppImage(e.Name()) {
				continue
			}
			path := filepath.Join(dir, e.Name())
			fi, err := os.Stat(path)
			if err != nil || !fi.Mode().IsRegular() {
				continue
			}
			c.mu.Lock()
			old, known := c.byPath[path]
			bad, wasBad := c.invalid[path]
			c.mu.Unlock()
			stamp := fi.ModTime().UnixNano()
			if known && old.Rules == rules && old.Size == fi.Size() && old.MTimeNS == stamp && fi.Mode()&0o100 != 0 && iconPresent(old) {
				found[path] = old
				continue
			}
			if wasBad && bad == stamp^fi.Size() {
				seenInvalid[path] = bad
				continue
			}
			it, err := c.inspect(ctx, path)
			if ctx.Err() != nil {
				return // shutting down: keep the previous state
			}
			if err != nil {
				seenInvalid[path] = stamp ^ fi.Size()
				events = append(events, Event{Kind: "invalid", Item: Item{FileName: e.Name(), FilePath: path}, Err: err})
				continue
			}
			if known && old.SHA256 == it.SHA256 {
				it.InstalledAt = old.InstalledAt
			}
			found[path] = it
		}
	}

	// Two files of the same app: the most recently installed one wins.
	apps := map[string]Item{}
	for _, it := range found {
		if cur, ok := apps[it.PackageID]; !ok || it.InstalledAt > cur.InstalledAt ||
			it.InstalledAt == cur.InstalledAt && it.FilePath > cur.FilePath {
			apps[it.PackageID] = it
		}
	}
	c.mu.Lock()
	for id, it := range apps {
		if old, ok := c.apps[id]; !ok {
			events = append(events, Event{Kind: "registered", Item: it})
		} else if old.SHA256 != it.SHA256 || old.FilePath != it.FilePath {
			events = append(events, Event{Kind: "updated", Item: it})
		}
	}
	for id, it := range c.apps {
		if _, ok := apps[id]; !ok {
			events = append(events, Event{Kind: "removed", Item: it})
		}
	}
	c.byPath, c.apps, c.invalid = found, apps, seenInvalid
	c.mu.Unlock()
	c.save(found)
	for _, e := range events {
		c.notify(e)
	}
}

func iconPresent(it Item) bool {
	if it.IconPath == "" {
		return true
	}
	_, err := os.Stat(it.IconPath)
	return err == nil
}

// inspect validates one file: metadata, digest, icon, execute permission.
func (c *Catalog) inspect(ctx context.Context, path string) (Item, error) {
	meta, icon, err := appimage.Read(ctx, path)
	if err != nil {
		return Item{}, err
	}
	f, err := os.Open(path)
	if err != nil {
		return Item{}, err
	}
	defer f.Close()
	sum, err := appimage.Digest(f)
	if err != nil {
		return Item{}, err
	}
	fi, err := f.Stat()
	if err != nil {
		return Item{}, err
	}
	if fi.Mode()&0o100 == 0 {
		// Being in the Applications folder is the permission to run.
		if err := f.Chmod(fi.Mode().Perm() | 0o111&(fi.Mode().Perm()>>2) | 0o100); err != nil {
			return Item{}, bus.Errorf("not_executable", "%s is not executable and cannot be made so", fi.Name())
		}
	}
	it := Item{Metadata: *meta, FileName: filepath.Base(path), FilePath: path, SHA256: sum, Size: fi.Size(),
		MTimeNS: fi.ModTime().UnixNano(), InstalledAt: time.Now().Unix(), Rules: rules}
	if icon != nil {
		it.IconPath = filepath.Join(c.cache, sum[:32]+"."+icon.Ext)
		if err := writeFile(it.IconPath, icon.Data); err != nil {
			return Item{}, err
		}
	}
	return it, nil
}

func writeFile(path string, data []byte) error {
	tmp, err := os.CreateTemp(filepath.Dir(path), ".tmp-")
	if err != nil {
		return err
	}
	defer os.Remove(tmp.Name())
	_, err = tmp.Write(data)
	if err = errors.Join(err, tmp.Close()); err != nil {
		return err
	}
	return os.Rename(tmp.Name(), path)
}

// save writes the index and drops icons nothing uses any more.
func (c *Catalog) save(items map[string]Item) {
	b, _ := json.MarshalIndent(slices.Collect(maps.Values(items)), "", " ")
	if err := writeFile(c.index(), b); err != nil {
		log.Printf("index: %v", err)
	}
	used := map[string]bool{c.index(): true}
	for _, it := range items {
		used[it.IconPath] = true
	}
	entries, _ := os.ReadDir(c.cache)
	for _, e := range entries {
		ext := filepath.Ext(e.Name())
		if p := filepath.Join(c.cache, e.Name()); !used[p] && e.Type().IsRegular() && (ext == ".png" || ext == ".svg") {
			os.Remove(p)
		}
	}
}

// Install copies source into the user's folder and registers it. The copy is
// checked before it gets its final name, so a bad file never shows up.
// Another version of the same app is only replaced when replace is set.
// progress (optional) is told how much is copied, starting with 0, once it is
// clear which app this is and that it will be installed.
func (c *Catalog) Install(ctx context.Context, source string, replace bool, progress func(m appimage.Metadata, done, total int64)) (Item, error) {
	if !filepath.IsAbs(source) {
		return Item{}, bus.Errorf("bad_request", "source_path must be absolute")
	}
	c.scan.Lock()
	defer c.scan.Unlock()
	src, err := os.Open(source)
	if err != nil {
		return Item{}, bus.Errorf("not_found", "cannot open %s: %v", filepath.Base(source), err)
	}
	defer src.Close()
	fi, err := src.Stat()
	if err != nil || !fi.Mode().IsRegular() {
		return Item{}, bus.Errorf("invalid_appimage", "%s is not a file", filepath.Base(source))
	}
	// Answer "already installed" before copying; everything is checked again
	// on the copy, which nobody else changes.
	early, _, err := appimage.Read(ctx, source)
	if err != nil {
		return Item{}, err
	}
	if same, err := c.conflict(early, source, replace); err != nil || same != nil {
		if err != nil {
			return Item{}, err
		}
		return *same, nil
	}
	tmp, err := os.CreateTemp(c.user, ".installing-")
	if err != nil {
		return Item{}, err
	}
	defer os.Remove(tmp.Name())
	var out io.Writer = tmp
	if progress != nil {
		progress(*early, 0, fi.Size())
		out = &meter{w: tmp, total: fi.Size(), report: func(n int64) { progress(*early, n, fi.Size()) }}
	}
	_, err = io.Copy(out, io.NewSectionReader(src, 0, 1<<62))
	err = errors.Join(err, tmp.Chmod(0o755), tmp.Sync(), tmp.Close())
	if err != nil {
		return Item{}, fmt.Errorf("copy: %w", err)
	}
	meta, _, err := appimage.Read(ctx, tmp.Name())
	if err != nil {
		return Item{}, err
	}
	name := filepath.Base(source)
	if !isAppImage(name) {
		name = strings.TrimLeft(name, ".") + ".AppImage"
	}
	dest := filepath.Join(c.user, name)
	old, exists := c.Get(meta.PackageID)
	if same, err := c.conflict(meta, tmp.Name(), replace); err != nil || same != nil {
		if err != nil {
			return Item{}, err
		}
		return *same, nil
	}
	if (!exists || old.FilePath != dest) && pathExists(dest) {
		// The name belongs to a different app.
		stem, ext := strings.TrimSuffix(name, filepath.Ext(name)), filepath.Ext(name)
		for n := 2; pathExists(dest); n++ {
			dest = filepath.Join(c.user, fmt.Sprintf("%s %d%s", stem, n, ext))
		}
	}
	// A running instance keeps the old inode, so replacing is safe.
	if err := os.Rename(tmp.Name(), dest); err != nil {
		return Item{}, err
	}
	if exists && old.FilePath != dest && filepath.Dir(old.FilePath) == c.user {
		if err := os.Remove(old.FilePath); err != nil {
			log.Printf("old version: %v", err)
		}
	}
	c.reconcile(ctx)
	c.mu.Lock()
	it, ok := c.byPath[dest]
	c.mu.Unlock()
	if !ok {
		return Item{}, bus.Errorf("internal", "the installed file could not be read back")
	}
	return it, nil
}

// conflict compares the AppImage at path with the installed app of the same
// id: the installed item if it is the very same file, an error if it is
// another one and may not be replaced.
func (c *Catalog) conflict(m *appimage.Metadata, path string, replace bool) (*Item, error) {
	old, ok := c.Get(m.PackageID)
	if !ok {
		return nil, nil
	}
	sum, err := digestOf(path)
	if err != nil {
		return nil, err
	}
	if sum == old.SHA256 {
		return &old, nil
	}
	if replace {
		return nil, nil
	}
	detail, _ := json.Marshal(map[string]string{"package_id": old.PackageID, "name": old.Name,
		"installed_version": old.Version, "new_version": m.Version})
	return nil, &bus.Error{Code: "already_installed", Message: old.Name + " is already installed", Detail: detail}
}

// meter reports every further 2% that passes through it.
type meter struct {
	w                 io.Writer
	done, last, total int64
	report            func(int64)
}

func (m *meter) Write(p []byte) (int, error) {
	n, err := m.w.Write(p)
	m.done += int64(n)
	if m.done-m.last >= m.total/50 {
		m.last = m.done
		m.report(m.done)
	}
	return n, err
}

func pathExists(p string) bool { _, err := os.Lstat(p); return err == nil }

func digestOf(path string) (string, error) {
	f, err := os.Open(path)
	if err != nil {
		return "", err
	}
	defer f.Close()
	return appimage.Digest(f)
}

// Uninstall deletes every file of the app.
func (c *Catalog) Uninstall(ctx context.Context, id string) error {
	c.scan.Lock()
	defer c.scan.Unlock()
	c.mu.Lock()
	var files []string
	for p, it := range c.byPath {
		if it.PackageID == id {
			files = append(files, p)
		}
	}
	c.mu.Unlock()
	if len(files) == 0 {
		return bus.Errorf("not_found", "%s is not installed", id)
	}
	var errs error
	for _, p := range files {
		if err := os.Remove(p); err != nil && !errors.Is(err, fs.ErrNotExist) {
			errs = errors.Join(errs, err)
		}
	}
	c.reconcile(ctx)
	if errs != nil {
		return bus.Errorf("remove_failed", "%v", errs)
	}
	return nil
}

// Watch reconciles whenever something changes in the folders (inotify),
// after a short quiet period. Blocks until ctx ends.
func (c *Catalog) Watch(ctx context.Context) error {
	fd, err := unix.InotifyInit1(unix.IN_CLOEXEC | unix.IN_NONBLOCK)
	if err != nil {
		return err
	}
	f := os.NewFile(uintptr(fd), "inotify") // uses the runtime poller
	defer f.Close()
	const mask = unix.IN_CLOSE_WRITE | unix.IN_MOVED_TO | unix.IN_MOVED_FROM | unix.IN_DELETE | unix.IN_ATTRIB |
		unix.IN_DELETE_SELF | unix.IN_MOVE_SELF | unix.IN_ONLYDIR
	for _, d := range c.dirs {
		if _, err := unix.InotifyAddWatch(fd, d, mask); err != nil && !errors.Is(err, unix.ENOENT) {
			log.Printf("watch %s: %v", d, err)
		}
	}
	changed := make(chan struct{}, 1)
	readErr := make(chan error, 1)
	go func() {
		buf := make([]byte, 64<<10)
		for {
			if _, err := f.Read(buf); err != nil {
				readErr <- err
				return
			}
			select {
			case changed <- struct{}{}:
			default:
			}
		}
	}()
	c.Reconcile(ctx) // after the watches exist, so nothing slips between
	quiet := time.NewTimer(time.Hour)
	quiet.Stop()
	for {
		select {
		case <-ctx.Done():
			return nil
		case err := <-readErr:
			return err
		case <-changed:
			quiet.Reset(300 * time.Millisecond)
		case <-quiet.C:
			if pathExists(c.user) {
				c.Reconcile(ctx)
				continue
			}
			// The folder itself was deleted: start over with a new one.
			if err := os.MkdirAll(c.user, 0o755); err != nil {
				return err
			}
			if _, err := unix.InotifyAddWatch(fd, c.user, mask); err != nil {
				return err
			}
			c.Reconcile(ctx)
		}
	}
}
