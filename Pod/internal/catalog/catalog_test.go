package catalog

import (
	"context"
	"os"
	"path/filepath"
	"testing"
	"time"

	"klara/pod/internal/bus"
	"klara/pod/internal/testimage"
)

func setup(t *testing.T) (*Catalog, string, chan Event) {
	root := t.TempDir()
	ev := make(chan Event, 32)
	c, err := New(filepath.Join(root, "Applications"), nil, filepath.Join(root, "cache"), func(e Event) { ev <- e })
	if err != nil {
		t.Fatal(err)
	}
	return c, root, ev
}

func expect(t *testing.T, ev chan Event, kind string) Event {
	t.Helper()
	select {
	case e := <-ev:
		if e.Kind != kind {
			t.Fatalf("got %s (%v), want %s", e.Kind, e.Err, kind)
		}
		return e
	case <-time.After(5 * time.Second):
		t.Fatalf("no %s event", kind)
	}
	panic("unreachable")
}

func TestInstallReplaceUninstall(t *testing.T) {
	c, root, ev := setup(t)
	ctx := context.Background()
	v1, v2 := filepath.Join(root, "Paint-1.AppImage"), filepath.Join(root, "Paint-2.AppImage")
	testimage.Build(t, v1, "paint", testimage.Desktop("Paint", "1"))
	testimage.Build(t, v2, "paint", testimage.Desktop("Paint", "2"))

	it, err := c.Install(ctx, v1, false, nil)
	if err != nil {
		t.Fatal(err)
	}
	expect(t, ev, "registered")
	if _, err := os.Stat(it.IconPath); err != nil {
		t.Error("icon is not cached")
	}
	if _, err := os.Stat(v1); err != nil {
		t.Error("the source must stay")
	}
	if _, err := c.Install(ctx, v2, false, nil); err == nil || bus.AsError(err).Code != "already_installed" {
		t.Fatalf("second install: %v", err)
	}
	if it, err = c.Install(ctx, v2, true, nil); err != nil || it.Version != "2" {
		t.Fatalf("replace: %v %+v", err, it)
	}
	expect(t, ev, "updated")
	if l := c.List(); len(l) != 1 || l[0].Version != "2" {
		t.Fatalf("list: %+v", l)
	}
	if err := c.Uninstall(ctx, it.PackageID); err != nil {
		t.Fatal(err)
	}
	expect(t, ev, "removed")
	left, _ := os.ReadDir(filepath.Join(root, "Applications"))
	if len(left) != 0 || len(c.List()) != 0 {
		t.Errorf("left behind: %v", left)
	}
}

func TestWatchFindsCopiedAndDeletedFiles(t *testing.T) {
	c, root, ev := setup(t)
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go c.Watch(ctx)
	time.Sleep(100 * time.Millisecond)
	src, dst := filepath.Join(root, "p.AppImage"), filepath.Join(root, "Applications", "p.AppImage")
	testimage.Build(t, src, "paint", testimage.Desktop("Paint", "1"))
	b, _ := os.ReadFile(src)
	os.WriteFile(dst, b, 0o644) // as a browser or cp leaves it: not executable
	expect(t, ev, "registered")
	if fi, _ := os.Stat(dst); fi.Mode()&0o100 == 0 {
		t.Error("the execute bit was not set")
	}
	os.Remove(dst)
	expect(t, ev, "removed")
}
