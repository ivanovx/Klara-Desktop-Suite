package launcher

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"golang.org/x/sys/unix"
)

const cgroupRoot = "/sys/fs/cgroup"

// cgroupOf returns the cgroup v2 path of a process ("/user.slice/…").
func cgroupOf(pid int) string {
	b, err := os.ReadFile(fmt.Sprintf("/proc/%d/cgroup", pid))
	if err != nil {
		return ""
	}
	for _, line := range strings.Split(string(b), "\n") {
		if p, ok := strings.CutPrefix(line, "0::"); ok {
			return p
		}
	}
	return ""
}

// cgroupPids lists every process of the cgroup and the ones below it.
func cgroupPids(cg string) (pids []int) {
	filepath.WalkDir(cgroupRoot+cg, func(p string, d os.DirEntry, err error) error {
		if err != nil || !d.IsDir() {
			return nil
		}
		b, _ := os.ReadFile(p + "/cgroup.procs")
		for _, f := range strings.Fields(string(b)) {
			if n, err := strconv.Atoi(f); err == nil && n > 0 {
				pids = append(pids, n)
			}
		}
		return nil
	})
	return
}

func cgroupPopulated(cg string) bool {
	b, err := os.ReadFile(cgroupRoot + cg + "/cgroup.events")
	return err == nil && strings.Contains(string(b), "populated 1")
}

// waitCgroupEmpty blocks until no process is left. The kernel signals every
// change of cgroup.events with POLLPRI, so nothing is polled on a timer.
func waitCgroupEmpty(cg string) {
	f, err := os.Open(cgroupRoot + cg + "/cgroup.events")
	if err != nil {
		return // already removed
	}
	defer f.Close()
	buf := make([]byte, 256)
	for {
		n, err := f.ReadAt(buf, 0)
		if n == 0 && err != nil {
			return
		}
		if !strings.Contains(string(buf[:n]), "populated 1") {
			return
		}
		fds := []unix.PollFd{{Fd: int32(f.Fd()), Events: unix.POLLPRI}}
		if _, err := unix.Poll(fds, -1); err != nil && !errors.Is(err, unix.EINTR) {
			return
		}
	}
}

// servesFuse reports whether pid is the process behind an AppImage mount.
func servesFuse(pid int) bool {
	dir := fmt.Sprintf("/proc/%d/fd", pid)
	fds, _ := os.ReadDir(dir)
	for _, fd := range fds {
		if t, _ := os.Readlink(filepath.Join(dir, fd.Name())); t == "/dev/fuse" {
			return true
		}
	}
	return false
}

// signalPid signals through a pidfd after re-checking the cgroup, so a
// recycled pid is never hit.
func signalPid(pid int, cg string, sig unix.Signal) {
	fd, err := unix.PidfdOpen(pid, 0)
	if err != nil {
		return
	}
	defer unix.Close(fd)
	if !strings.HasPrefix(cgroupOf(pid), cg) {
		return
	}
	unix.PidfdSendSignal(fd, sig, nil, 0)
}

func killCgroup(cg string) {
	if os.WriteFile(cgroupRoot+cg+"/cgroup.kill", []byte("1"), 0) == nil {
		return
	}
	for _, p := range cgroupPids(cg) { // kernel older than 5.14
		signalPid(p, cg, unix.SIGKILL)
	}
}

func waitPid(pid int) {
	fd, err := unix.PidfdOpen(pid, 0)
	if err != nil {
		return
	}
	defer unix.Close(fd)
	for {
		_, err := unix.Poll([]unix.PollFd{{Fd: int32(fd), Events: unix.POLLIN}}, -1)
		if !errors.Is(err, unix.EINTR) {
			return
		}
	}
}

// cleanDeadMounts detaches AppImage mounts whose server was killed; a live
// mount answers stat, a dead one fails with ENOTCONN.
func cleanDeadMounts() {
	b, err := os.ReadFile("/proc/self/mountinfo")
	if err != nil {
		return
	}
	for _, line := range strings.Split(string(b), "\n") {
		f := strings.Fields(line)
		if len(f) < 5 || !strings.HasPrefix(filepath.Base(f[4]), ".mount_") {
			continue
		}
		var st unix.Stat_t
		if errors.Is(unix.Stat(f[4], &st), unix.ENOTCONN) {
			unmount(f[4])
		}
	}
}

func until(d time.Duration, ok func() bool) bool {
	for end := time.Now().Add(d); time.Now().Before(end); time.Sleep(5 * time.Millisecond) {
		if ok() {
			return true
		}
	}
	return ok()
}
