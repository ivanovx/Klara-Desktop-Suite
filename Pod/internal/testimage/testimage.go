// Package testimage builds small AppImages for tests.
package testimage

import (
	"os"
	"os/exec"
	"path/filepath"
	"testing"
)

// Runtime is the ELF part; it only has to be a program of this machine.
const Runtime = "/bin/true"

// Build writes an AppImage at path whose .desktop file is name+".desktop".
// More files can follow as paths inside the image.
func Build(t testing.TB, path, name, desktop string, files ...string) {
	t.Helper()
	if _, err := exec.LookPath("mksquashfs"); err != nil {
		t.Skip("mksquashfs is not installed")
	}
	dir := filepath.Join(t.TempDir(), "AppDir")
	os.MkdirAll(dir, 0o755)
	write := func(n, s string, mode os.FileMode) {
		if err := os.WriteFile(filepath.Join(dir, n), []byte(s), mode); err != nil {
			t.Fatal(err)
		}
	}
	write("AppRun", "#!/bin/sh\n", 0o755)
	write(name+".desktop", desktop, 0o644)
	write("pic.svg", `<svg xmlns="http://www.w3.org/2000/svg"/>`, 0o644)
	for _, f := range files {
		os.MkdirAll(filepath.Join(dir, filepath.Dir(f)), 0o755)
		write(f, "", 0o644)
	}
	os.Symlink("pic.svg", filepath.Join(dir, ".DirIcon"))
	sq := filepath.Join(t.TempDir(), "fs.sqfs")
	if out, err := exec.Command("mksquashfs", dir, sq, "-quiet", "-no-progress", "-root-owned", "-noappend").CombinedOutput(); err != nil {
		t.Fatalf("mksquashfs: %v %s", err, out)
	}
	elf, err := os.ReadFile(Runtime)
	if err != nil {
		t.Fatal(err)
	}
	copy(elf[8:], "AI\x02") // the AppImage type 2 mark
	fs, _ := os.ReadFile(sq)
	if err := os.WriteFile(path, append(elf, fs...), 0o755); err != nil {
		t.Fatal(err)
	}
}

func Desktop(name, version string) string {
	return "[Desktop Entry]\nType=Application\nName=" + name + "\nExec=x %F\nIcon=pic\nCategories=Utility;Graphics;\nMimeType=image/png;\nStartupWMClass=" + name + "Win\nX-AppImage-Version=" + version + "\n"
}
