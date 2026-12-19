package appimage

import (
	"context"
	"os"
	"path/filepath"
	"slices"
	"testing"

	"klara/pod/internal/bus"
	"klara/pod/internal/testimage"
)

func TestRead(t *testing.T) {
	p := filepath.Join(t.TempDir(), "x.AppImage")
	testimage.Build(t, p, "org.Example.Paint", testimage.Desktop("Paint", "1.2"))
	m, icon, err := Read(context.Background(), p)
	if err != nil {
		t.Fatal(err)
	}
	if m.Name != "Paint" || m.Version != "1.2" || m.StartupWMClass != "PaintWin" || !m.WantsPaths ||
		!slices.Equal(m.Categories, []string{"Utility", "Graphics"}) || !slices.Equal(m.MimeTypes, []string{"image/png"}) {
		t.Errorf("metadata: %+v", m)
	}
	if !ValidPackageID(m.PackageID) {
		t.Errorf("package id %q", m.PackageID)
	}
	if icon == nil || len(icon.Data) == 0 {
		t.Error("no icon through the .DirIcon link")
	}
}

func TestReadRejects(t *testing.T) {
	dir := t.TempDir()
	good := filepath.Join(dir, "good")
	testimage.Build(t, good, "a", testimage.Desktop("A", "1"))
	b, _ := os.ReadFile(good)
	for name, data := range map[string][]byte{
		"text": []byte("#!/bin/sh\necho hi\n"), "empty": nil,
		"truncated": b[:len(b)-5000], "header only": b[:100],
	} {
		p := filepath.Join(dir, "bad")
		os.WriteFile(p, data, 0o755)
		if _, _, err := Read(context.Background(), p); err == nil || bus.AsError(err).Code != "invalid_appimage" {
			t.Errorf("%s: %v", name, err)
		}
	}
}

func TestPackageIDIsSafe(t *testing.T) {
	for _, s := range []string{"../../etc/passwd", "a b/c", "Ünï", "x;rm -rf", "%n"} {
		id := PackageID(s)
		if id != "" && !ValidPackageID(id) {
			t.Errorf("%q → %q", s, id)
		}
		for _, r := range id {
			if r == '/' || r == ' ' || r == ';' || r == '%' {
				t.Errorf("%q → %q", s, id)
			}
		}
	}
}

// Firefox's AppImage says Terminal=true; it must not need a terminal.
func TestTerminalOnlyForConsolePrograms(t *testing.T) {
	desktop := testimage.Desktop("A", "1") + "Terminal=true\n"
	for want, files := range map[bool][]string{
		true:  {"usr/lib/libncursesw.so.6", "usr/share/doc/libgtk-3/readme"},
		false: {"usr/lib/firefox/libxul.so"},
	} {
		p := filepath.Join(t.TempDir(), "x.AppImage")
		testimage.Build(t, p, "a", desktop, files...)
		m, _, err := Read(context.Background(), p)
		if err != nil || m.Terminal != want {
			t.Errorf("%v: terminal %v, %v", files, m.Terminal, err)
		}
	}
}
