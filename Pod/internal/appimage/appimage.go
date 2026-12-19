// Package appimage reads type 2 AppImages without executing them: an ELF
// runtime followed by a squashfs image that holds the .desktop file and the
// icon. Nothing from the file runs until the user launches it.
package appimage

import (
	"bytes"
	"context"
	"crypto/sha256"
	"debug/elf"
	"encoding/binary"
	"encoding/hex"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"sort"
	"strconv"
	"strings"
	"time"

	"klara/pod/internal/bus"
)

// Metadata is what the shell needs to know about an app.
type Metadata struct {
	PackageID      string   `json:"package_id"`
	Name           string   `json:"name"`
	Comment        string   `json:"comment,omitempty"`
	DesktopAppID   string   `json:"desktop_app_id"`
	StartupWMClass string   `json:"startup_wm_class,omitempty"`
	Version        string   `json:"version,omitempty"`
	Categories     []string `json:"categories,omitempty"`
	MimeTypes      []string `json:"mime_types,omitempty"`
	Terminal       bool     `json:"terminal,omitempty"`
	// Exec takes file paths (%f/%F) rather than URLs.
	WantsPaths bool `json:"wants_paths,omitempty"`
	// The runtime loads libfuse.so.2 from the system (old runtimes).
	NeedsLibfuse2 bool `json:"needs_libfuse2,omitempty"`
}

// Icon is the app icon, "svg" or "png".
type Icon struct {
	Data []byte
	Ext  string
}

const maxIcon = 8 << 20

func invalid(format string, a ...any) error { return bus.Errorf("invalid_appimage", format, a...) }

// Offset validates the runtime and returns where the squashfs image starts.
func Offset(f *os.File) (int64, error) {
	var head [16]byte
	if _, err := f.ReadAt(head[:], 0); err != nil || !bytes.Equal(head[:4], []byte(elf.ELFMAG)) {
		return 0, invalid("not an AppImage (no ELF header)")
	}
	switch {
	case head[8] == 'A' && head[9] == 'I' && head[10] == 2:
	case head[8] == 'A' && head[9] == 'I' && head[10] == 1:
		return 0, bus.Errorf("unsupported_type", "type 1 AppImages are not supported")
	default:
		return 0, invalid("not an AppImage (no AppImage signature)")
	}
	e, err := elf.NewFile(f)
	if err != nil {
		return 0, invalid("damaged runtime: %v", err)
	}
	want := map[string]elf.Machine{"amd64": elf.EM_X86_64, "arm64": elf.EM_AARCH64}[runtime.GOARCH]
	if want != 0 && e.Machine != want {
		return 0, bus.Errorf("wrong_architecture", "the app is built for %s", strings.TrimPrefix(e.Machine.String(), "EM_"))
	}
	if e.Class != elf.ELFCLASS64 || e.Data != elf.ELFDATA2LSB {
		return 0, bus.Errorf("wrong_architecture", "only 64-bit little-endian AppImages are supported")
	}
	// The image starts where the ELF file ends: after the section header
	// table or the last section, whichever is later.
	var eh [64]byte
	if _, err := f.ReadAt(eh[:], 0); err != nil {
		return 0, invalid("damaged runtime")
	}
	le := binary.LittleEndian
	shoff := le.Uint64(eh[40:])
	end := shoff + uint64(le.Uint16(eh[58:]))*uint64(le.Uint16(eh[60:]))
	for _, s := range e.Sections {
		if s.Type != elf.SHT_NOBITS && s.Offset+s.FileSize > end {
			end = s.Offset + s.FileSize
		}
	}
	fi, err := f.Stat()
	if err != nil {
		return 0, err
	}
	if end > uint64(fi.Size()) {
		return 0, invalid("the file is incomplete")
	}
	var sb [48]byte
	if _, err := f.ReadAt(sb[:], int64(end)); err != nil || string(sb[:4]) != "hsqs" {
		return 0, invalid("no squashfs image after the runtime")
	}
	if used := le.Uint64(sb[40:]); used > uint64(fi.Size())-end {
		return 0, invalid("the file is incomplete (still downloading?)")
	}
	return int64(end), nil
}

// Digest is the SHA-256 of the file: the app's identity.
func Digest(f *os.File) (string, error) {
	h := sha256.New()
	if _, err := io.Copy(h, io.NewSectionReader(f, 0, 1<<62)); err != nil {
		return "", err
	}
	return hex.EncodeToString(h.Sum(nil)), nil
}

// Read extracts the metadata and icon of the AppImage at path.
func Read(ctx context.Context, path string) (*Metadata, *Icon, error) {
	f, err := os.Open(path)
	if err != nil {
		return nil, nil, err
	}
	defer f.Close()
	off, err := Offset(f)
	if err != nil {
		return nil, nil, err
	}
	rt := make([]byte, min(off, 4<<20))
	if _, err := f.ReadAt(rt, 0); err != nil {
		return nil, nil, err
	}
	tmp, err := os.MkdirTemp("", "klara-pod-")
	if err != nil {
		return nil, nil, err
	}
	defer os.RemoveAll(tmp)
	x := extractor{ctx: ctx, image: path, offset: off, root: filepath.Join(tmp, "root")}
	if err := x.extract("*.desktop", ".DirIcon", "*.png", "*.svg"); err != nil {
		return nil, nil, err
	}
	names, _ := filepath.Glob(filepath.Join(x.root, "*.desktop"))
	if len(names) == 0 {
		return nil, nil, invalid("no .desktop file inside")
	}
	sort.Strings(names)
	name := filepath.Base(names[0])
	text, err := x.read(name)
	if err != nil {
		return nil, nil, invalid("cannot read %s: %v", name, err)
	}
	d := parseDesktop(string(text))
	m := &Metadata{
		Name:           d["Name"],
		Comment:        d["Comment"],
		DesktopAppID:   strings.TrimSuffix(name, ".desktop"),
		StartupWMClass: d["StartupWMClass"],
		Version:        d["X-AppImage-Version"],
		Categories:     list(d["Categories"]),
		MimeTypes:      list(d["MimeType"]),
		Terminal:       d["Terminal"] == "true" && !x.graphical(),
		WantsPaths:     strings.Contains(d["Exec"], "%f") || strings.Contains(d["Exec"], "%F"),
		// Static runtimes only mention "libfuse" in messages; the old one
		// dlopens this exact name.
		NeedsLibfuse2: bytes.Contains(rt, []byte("libfuse.so.2")),
	}
	if m.Name == "" {
		m.Name = m.DesktopAppID
	}
	m.PackageID = PackageID(m.DesktopAppID)
	if m.PackageID == "" {
		return nil, nil, invalid("%s has no usable application id", name)
	}
	return m, x.icon(d["Icon"]), nil
}

var unsafeID = regexp.MustCompile(`[^a-z0-9._]+`)

// PackageID makes an id safe for file names, cgroup units and bus payloads.
// It comes from the .desktop file name, which stays the same between
// versions (unlike the file name) and languages (unlike the app name).
func PackageID(desktopID string) string {
	s := strings.Trim(unsafeID.ReplaceAllString(strings.ToLower(desktopID), "-"), "-._")
	if len(s) > 100 {
		s = strings.Trim(s[:100], "-._")
	}
	return s
}

// ValidPackageID reports whether id could have come from [PackageID].
func ValidPackageID(id string) bool { return id != "" && PackageID(id) == id }

func parseDesktop(text string) map[string]string {
	out := map[string]string{}
	in := false
	for _, line := range strings.Split(text, "\n") {
		line = strings.TrimSpace(line)
		if strings.HasPrefix(line, "[") {
			in = line == "[Desktop Entry]"
			continue
		}
		if k, v, ok := strings.Cut(line, "="); in && ok && !strings.HasPrefix(line, "#") {
			out[strings.TrimSpace(k)] = strings.TrimSpace(v)
		}
	}
	return out
}

func list(s string) (out []string) {
	for _, x := range strings.Split(s, ";") {
		if x = strings.TrimSpace(x); x != "" {
			out = append(out, x)
		}
	}
	return
}

type extractor struct {
	ctx    context.Context
	image  string
	offset int64
	root   string
}

func (x *extractor) extract(files ...string) error {
	ctx, cancel := context.WithTimeout(x.ctx, 60*time.Second)
	defer cancel()
	args := append([]string{"-o", strconv.FormatInt(x.offset, 10), "-f", "-no-progress", "-no-xattrs", "-d", x.root, x.image}, files...)
	out, err := exec.CommandContext(ctx, "unsquashfs", args...).CombinedOutput()
	if err != nil {
		if _, ok := err.(*exec.ExitError); ok && ctx.Err() == nil {
			return invalid("cannot read the app's files: %s", strings.TrimSpace(string(out)))
		}
		return fmt.Errorf("unsquashfs: %w", err)
	}
	return nil
}

// guiLibrary matches files that only programs with windows bring along.
var guiLibrary = regexp.MustCompile(`/(libxul|libcef|lib(moz)?gtk[-a-z0-9_]*|libgdk[-a-z0-9_]*|libQt[0-9]?(Gui|Widgets|Quick)|libwayland-client|libX11|libxcb|libSDL[0-9]?|libflutter_linux_gtk|chrome_100_percent)[-.0-9a-z]*\.(so|pak)`)

// graphical reports whether the app draws windows. Some AppImages of such
// programs (Firefox, for one) claim Terminal=true by mistake.
func (x *extractor) graphical() bool {
	ctx, cancel := context.WithTimeout(x.ctx, 60*time.Second)
	defer cancel()
	out, err := exec.CommandContext(ctx, "unsquashfs", "-o", strconv.FormatInt(x.offset, 10), "-l", x.image).Output()
	return err == nil && guiLibrary.Match(out)
}

// read returns a file of the image, following symlinks inside it (the root
// .desktop and icon usually link into usr/share). Links are resolved against
// the image root, so they can never reach the host's files.
func (x *extractor) read(name string) ([]byte, error) {
	for range 8 {
		name = filepath.Clean("/" + name)
		p := filepath.Join(x.root, name)
		fi, err := os.Lstat(p)
		if os.IsNotExist(err) {
			if err := x.extract(strings.TrimPrefix(name, "/")); err != nil {
				return nil, err
			}
			fi, err = os.Lstat(p)
		}
		if err != nil {
			return nil, err
		}
		if fi.Mode()&os.ModeSymlink != 0 {
			t, err := os.Readlink(p)
			if err != nil {
				return nil, err
			}
			if !filepath.IsAbs(t) {
				t = filepath.Join(filepath.Dir(name), t)
			}
			name = t
			continue
		}
		if !fi.Mode().IsRegular() || fi.Size() > maxIcon {
			return nil, fmt.Errorf("%s is not a small regular file", name)
		}
		// A linked parent directory could still lead outside.
		real, err := filepath.EvalSymlinks(p)
		if err != nil {
			return nil, err
		}
		root, err := filepath.EvalSymlinks(x.root)
		if err != nil {
			return nil, err
		}
		if !strings.HasPrefix(real, root+"/") {
			return nil, fmt.Errorf("%s leads outside the image", name)
		}
		return os.ReadFile(real)
	}
	return nil, fmt.Errorf("too many symlinks")
}

func (x *extractor) icon(name string) *Icon {
	try := func(p string) *Icon {
		b, err := x.read(p)
		if err != nil {
			return nil
		}
		if bytes.HasPrefix(b, []byte("\x89PNG\r\n\x1a\n")) {
			return &Icon{b, "png"}
		}
		if bytes.Contains(b[:min(len(b), 4096)], []byte("<svg")) {
			return &Icon{b, "svg"}
		}
		return nil
	}
	if name = filepath.Base(name); name != "." && name != "/" {
		name = strings.TrimSuffix(strings.TrimSuffix(name, ".png"), ".svg")
		for _, p := range []string{name + ".svg", name + ".png"} {
			if _, err := os.Lstat(filepath.Join(x.root, p)); err == nil {
				if i := try(p); i != nil {
					return i
				}
			}
		}
	}
	return try(".DirIcon")
}
