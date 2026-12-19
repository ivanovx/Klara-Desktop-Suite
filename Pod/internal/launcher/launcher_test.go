package launcher

import (
	"context"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"klara/pod/internal/appimage"
	"klara/pod/internal/catalog"
)

func setup(t *testing.T) (*Launcher, string, chan Exit) {
	if exec.Command("systemctl", "--user", "show-environment").Run() != nil {
		t.Skip("no systemd user session")
	}
	root := t.TempDir()
	ex := make(chan Exit, 4)
	l, err := New(root+"/run", root+"/logs", root+"/state", root+"/bus", func(e Exit) { ex <- e })
	if err != nil {
		t.Fatal(err)
	}
	l.fuse = func(bool) error { return nil }
	return l, root, ex
}

func app(t *testing.T, root, script string) catalog.Item {
	p := filepath.Join(root, "app")
	if err := os.WriteFile(p, []byte("#!/bin/bash\n"+script), 0o755); err != nil {
		t.Fatal(err)
	}
	return catalog.Item{Metadata: appimage.Metadata{PackageID: "test-app", Name: "Test", WantsPaths: true}, FilePath: p}
}

func wait(t *testing.T, ex chan Exit) Exit {
	t.Helper()
	select {
	case e := <-ex:
		return e
	case <-time.After(15 * time.Second):
		t.Fatal("no exit")
	}
	panic("unreachable")
}

func TestEnvironmentArgumentsAndExitCode(t *testing.T) {
	t.Setenv("DISPLAY", ":7")
	l, root, ex := setup(t)
	it := app(t, root, `echo "$WAYLAND_DISPLAY|$DISPLAY|$TTBUS_SOCK|$APP_INSTANCE_ID|$1|$2" >&2; exit 3`)
	i, err := l.Launch(it, Options{Args: []string{"-a"}, URI: "file:///tmp/a%20b.txt", WaylandDisplay: "klara-9"})
	if err != nil {
		t.Fatal(err)
	}
	e := wait(t, ex)
	want := "klara-9||" + root + "/bus|" + i.InstanceID + "|-a|/tmp/a b.txt"
	if e.Code == nil || *e.Code != 3 || e.Tail != want {
		t.Errorf("code %v, stderr %q, want %q", e.Code, e.Tail, want)
	}
	if n, _ := os.ReadDir(root + "/state"); len(n) != 0 {
		t.Error("state left behind")
	}
}

func TestStopEndsForkedChildrenToo(t *testing.T) {
	l, root, ex := setup(t)
	// The main process ends at once; a detached child that ignores SIGTERM stays.
	i, err := l.Launch(app(t, root, `setsid bash -c 'trap "" TERM; while :; do sleep 60; done' & sleep 0.3`), Options{})
	if err != nil {
		t.Fatal(err)
	}
	time.Sleep(time.Second)
	if len(l.Instances("test-app")) != 1 {
		t.Fatal("an app lives as long as its last process")
	}
	start := time.Now()
	if err := l.Stop(context.Background(), i.InstanceID, false); err != nil {
		t.Fatal(err)
	}
	if d := time.Since(start); d < 2900*time.Millisecond || d > 5*time.Second {
		t.Errorf("SIGKILL after %v", d)
	}
	if e := wait(t, ex); !e.Requested {
		t.Error("exit not marked as requested")
	}
	if p := cgroupPids(i.Cgroup); len(p) != 0 {
		t.Errorf("alive: %v", p)
	}
}

func TestLimitsAndExtractFallback(t *testing.T) {
	l, root, ex := setup(t)
	l.fuse = func(bool) error { return errors.New("no fuse") }
	i, err := l.Launch(app(t, root, `echo "$1 $TMPDIR" >&2; touch $TMPDIR/x; sleep 60`), Options{Limits: Limits{MemoryMaxMB: 64}})
	if err != nil {
		t.Fatal(err)
	}
	if i.Mode != ModeExtract {
		t.Errorf("mode %s", i.Mode)
	}
	if b, _ := os.ReadFile(cgroupRoot + i.Cgroup + "/memory.max"); strings.TrimSpace(string(b)) != "67108864" {
		t.Errorf("memory.max %q", b)
	}
	time.Sleep(300 * time.Millisecond)
	l.Stop(context.Background(), i.InstanceID, true)
	if e := wait(t, ex); e.Tail != "--appimage-extract-and-run "+root+"/run/"+i.InstanceID {
		t.Errorf("stderr %q", e.Tail)
	}
	if n, _ := os.ReadDir(root + "/run"); len(n) != 0 {
		t.Error("extract directory left behind")
	}
}

func TestRecoverAdoptsRunningApps(t *testing.T) {
	l, root, ex := setup(t)
	i, err := l.Launch(app(t, root, `sleep 60`), Options{})
	if err != nil {
		t.Fatal(err)
	}
	os.MkdirAll(root+"/run/dead", 0o700)
	ex2 := make(chan Exit, 1)
	l2, _ := New(root+"/run", root+"/logs", root+"/state", "", func(e Exit) { ex2 <- e })
	l2.Recover()
	if got := l2.Instances(""); len(got) != 1 || got[0].InstanceID != i.InstanceID {
		t.Fatalf("%+v", got)
	}
	if _, err := os.Stat(root + "/run/dead"); err == nil {
		t.Error("stale directory kept")
	}
	if err := l2.Stop(context.Background(), i.InstanceID, false); err != nil {
		t.Fatal(err)
	}
	if e := wait(t, ex2); e.Code != nil || !e.Requested {
		t.Errorf("%+v", e)
	}
	wait(t, ex)
}
