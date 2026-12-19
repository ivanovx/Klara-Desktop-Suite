package orchestrator

import (
	"context"
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"testing"
	"time"

	"klara/pod/internal/bus"
	"klara/pod/internal/launcher"
	"klara/pod/internal/testimage"
)

func TestLifecycleOverTheBus(t *testing.T) {
	if exec.Command("systemctl", "--user", "show-environment").Run() != nil {
		t.Skip("no systemd user session")
	}
	root := t.TempDir()
	sock := filepath.Join(root, "bus")
	l, err := bus.Listen(sock)
	if err != nil {
		t.Fatal(err)
	}
	defer l.Close()
	go bus.NewBroker().Serve(l)

	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()
	seen := make(chan *bus.Message, 64)
	c, err := bus.Dial(sock, func(m *bus.Message) { seen <- m }, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	if err := c.Subscribe(ctx, "app.*", "catalog.*"); err != nil {
		t.Fatal(err)
	}
	next := func(topics ...string) map[string]any {
		t.Helper()
		select {
		case m := <-seen:
			if !slices.Contains(topics, m.Topic) {
				t.Fatalf("got %s %s, want %v", m.Topic, m.Payload, topics)
			}
			var v map[string]any
			json.Unmarshal(m.Payload, &v)
			return v
		case <-ctx.Done():
			t.Fatalf("no %v", topics)
		}
		return nil
	}

	s, err := New(Config{AppsDir: root + "/Applications", CacheDir: root + "/cache", RuntimeDir: root + "/rt", Socket: sock})
	if err != nil {
		t.Fatal(err)
	}
	go s.Run(ctx)
	next("catalog.ready")

	src := filepath.Join(root, "Paint.AppImage")
	testimage.Build(t, src, "paint", testimage.Desktop("Paint", "1"))
	var item AppItem
	if err := c.Request(ctx, "app.install", map[string]any{"source_path": src}, &item); err != nil {
		t.Fatal(err)
	}
	if v := next("app.installing"); v["name"] != "Paint" || v["done"] != 0.0 {
		t.Errorf("%v", v)
	}
	finished, registered := false, false
	for !finished || !registered {
		v := next("app.installing", "catalog.app_registered", "app.install_finished")
		if _, is := v["done"]; is {
			continue
		}
		if ok, is := v["ok"]; is {
			finished = true
			if ok != true || !registered {
				t.Errorf("%v", v)
			}
			continue
		}
		registered = true
		if v["package_id"] != item.PackageID || v["is_running"] != false {
			t.Errorf("%v", v)
		}
	}

	// The fixture's runtime is /bin/true: it starts, and ends with 0.
	var started struct {
		InstanceID string `json:"instance_id"`
	}
	if err := c.Request(ctx, "app.launch", map[string]any{"package_id": item.PackageID}, &started); err != nil {
		t.Fatal(err)
	}
	next("app.starting")
	if v := next("app.bound"); v["instance_id"] != started.InstanceID || v["sha256"] == "" {
		t.Errorf("%v", v)
	}
	if v := next("app.exited"); v["exit_code"] != 0.0 {
		t.Errorf("%v", v)
	}

	for topic, want := range map[string]string{"app.stop": "not_running", "app.launch": "not_found"} {
		pkg := item.PackageID
		if topic == "app.launch" {
			pkg = "nothing"
		}
		if err := c.Request(ctx, topic, map[string]any{"package_id": pkg}, nil); err == nil || bus.AsError(err).Code != want {
			t.Errorf("%s: %v", topic, err)
		}
	}
	if err := c.Request(ctx, "app.uninstall", map[string]any{"package_id": item.PackageID}, nil); err != nil {
		t.Fatal(err)
	}
	next("catalog.app_removed")
	if _, err := os.Stat(item.FilePath); err == nil {
		t.Error("file kept")
	}
	if _, err := os.Stat(src); err != nil {
		t.Error("source deleted")
	}
}

func TestFailedStartIsReported(t *testing.T) {
	s := &Service{windows: map[int64]window{3: {"p", "ok"}}, opts: map[string]launcher.Options{}, known: map[string]bool{}}
	s.report(launcher.Exit{Instance: launcher.Instance{PackageID: "p", InstanceID: "ok"}})
	if len(s.windows) != 0 {
		t.Error("windows of an ended app stay")
	}
	if !mountFailed("fuse: failed\nCannot mount AppImage, please check your FUSE setup.") || mountFailed("confuse: bad option") {
		t.Error("mountFailed")
	}
}
