package bus

import (
	"context"
	"encoding/binary"
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func deadline(t *testing.T) context.Context {
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	t.Cleanup(cancel)
	return ctx
}

// asApp connects a client that the broker takes for a program of package
// pkg, as it would one running in an app's cgroup.
func asApp(t *testing.T, path string, b *Broker, pkg, instance string, onNotice func(*Message)) *Client {
	t.Helper()
	b.mu.Lock()
	before := map[*peer]bool{}
	for p := range b.peers {
		before[p] = true
	}
	b.mu.Unlock()
	c := dial(t, path, onNotice, nil)
	if err := c.Subscribe(deadline(t)); err != nil { // the broker knows it now
		t.Fatal(err)
	}
	b.mu.Lock()
	defer b.mu.Unlock()
	for p := range b.peers {
		if !before[p] {
			p.sender.PackageID, p.sender.InstanceID = pkg, instance
		}
	}
	return c
}

func TestAppsMayListenButNotCommand(t *testing.T) {
	path, b := startBus(t)
	ctx := deadline(t)
	got := make(chan *Message, 8)
	shell := dial(t, path, func(m *Message) { got <- m }, func(context.Context, *Message) (any, error) { return "done", nil })
	if err := shell.Subscribe(ctx, "*"); err != nil {
		t.Fatal(err)
	}
	if err := shell.Offer(ctx, "app.list", "app.launch", "session.unlock", "account.delete"); err != nil {
		t.Fatal(err)
	}
	heard := make(chan *Message, 8)
	app := asApp(t, path, b, "evil", "i1", func(m *Message) { heard <- m })

	for _, topic := range []string{"app.launch", "session.unlock", "account.delete"} {
		if c := code(app.Request(ctx, topic, struct{}{}, nil)); c != "denied" {
			t.Errorf("%s: code %q", topic, c)
		}
	}
	if err := app.Request(ctx, "app.list", struct{}{}, nil); err != nil {
		t.Errorf("app.list: %v", err)
	}
	for _, topic := range []string{"app.stop", "app.*", "session.lock", "theme.changed", "*"} {
		if c := code(app.Offer(ctx, topic)); c != "denied" {
			t.Errorf("offer %s: code %q", topic, c)
		}
	}
	// A faked system notice goes nowhere; one of its own arrives, signed by
	// the bus whatever the app claims.
	app.Notice("app.exited", map[string]string{"instance_id": "other"})
	app.write(&Message{Type: TypeNotice, Topic: "evil.hello", Sender: &Sender{PackageID: "firefox"}})
	select {
	case m := <-got:
		if m.Topic != "evil.hello" || m.Sender.PackageID != "evil" || m.Sender.PID != os.Getpid() {
			t.Errorf("%s from %+v", m.Topic, m.Sender)
		}
	case <-ctx.Done():
		t.Fatal("no notice")
	}
	if err := app.Subscribe(ctx, "catalog.*"); err != nil {
		t.Fatal(err)
	}
	shell.Notice("catalog.ready", 1)
	select {
	case m := <-heard:
		if m.Topic != "catalog.ready" {
			t.Errorf("heard %s", m.Topic)
		}
	case <-ctx.Done():
		t.Fatal("apps may listen")
	}
}

func TestSenderCarriesTheDigestWhileTheAppRuns(t *testing.T) {
	path, b := startBus(t)
	ctx := deadline(t)
	got := make(chan *Message, 4)
	appd := dial(t, path, func(m *Message) { got <- m }, nil)
	if err := appd.Subscribe(ctx, "paint.*"); err != nil {
		t.Fatal(err)
	}
	app := asApp(t, path, b, "paint", "i1", nil)
	for _, step := range []struct{ topic, want string }{{"app.bound", "abc"}, {"app.exited", ""}} {
		appd.Notice(step.topic, map[string]string{"instance_id": "i1", "sha256": "abc"})
		if err := appd.Subscribe(ctx); err != nil { // the notice was handled
			t.Fatal(err)
		}
		app.Notice("paint.saved", 1)
		select {
		case m := <-got:
			if m.Sender.SHA256 != step.want {
				t.Errorf("after %s: digest %q", step.topic, m.Sender.SHA256)
			}
		case <-ctx.Done():
			t.Fatal("no notice")
		}
	}
}

func TestListen(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "bus")
	l, err := Listen(path)
	if err != nil {
		t.Fatal(err)
	}
	if fi, _ := os.Stat(path); fi.Mode().Perm() != 0o600 {
		t.Errorf("mode %v", fi.Mode())
	}
	if _, err := Listen(path); err == nil {
		t.Error("two buses on one path")
	}
	// A bus that crashed leaves its socket behind.
	l.(*net.UnixListener).SetUnlinkOnClose(false)
	l.Close()
	if l, err = Listen(path); err != nil {
		t.Errorf("stale socket: %v", err)
	} else {
		l.Close()
	}
	file := filepath.Join(dir, "file")
	os.WriteFile(file, []byte("keep"), 0o600)
	if _, err := Listen(file); err == nil {
		t.Error("took the place of a file")
	}
	if s, _ := os.ReadFile(file); string(s) != "keep" {
		t.Error("the file is gone")
	}
}

func TestBrokenPeersDoNotStopTheBus(t *testing.T) {
	path, b := startBus(t)
	ctx := deadline(t)
	prov := dial(t, path, nil, func(context.Context, *Message) (any, error) { return 1, nil })
	if err := prov.Offer(ctx, "x.ping"); err != nil {
		t.Fatal(err)
	}
	good := dial(t, path, nil, nil)
	ping := func(after string) {
		if err := good.Request(ctx, "x.ping", 0, nil); err != nil {
			t.Fatalf("after %s: %v", after, err)
		}
	}
	// Each is hung up on: a frame that is too large, one that is not JSON.
	huge := binary.BigEndian.AppendUint32(nil, MaxFrame+1)
	junk := append(binary.BigEndian.AppendUint32(nil, 3), "{{{"...)
	for name, frame := range map[string][]byte{"huge": huge, "junk": junk} {
		c, err := net.Dial("unix", path)
		if err != nil {
			t.Fatal(err)
		}
		c.SetDeadline(time.Now().Add(5 * time.Second))
		c.Write(frame)
		if n, err := c.Read(make([]byte, 1)); n != 0 || err == nil || os.IsTimeout(err) {
			t.Errorf("%s: still connected (%v)", name, err)
		}
		c.Close()
		ping(name)
	}
	// One that subscribes and never reads.
	slow, err := net.Dial("unix", path)
	if err != nil {
		t.Fatal(err)
	}
	defer slow.Close()
	frame, _ := encode(&Message{Type: TypeSubscribe, ID: 1, Payload: []byte(`{"patterns":["x.news"]}`)})
	slow.Write(frame)
	if _, err := ReadMessage(slow); err != nil {
		t.Fatal(err)
	}
	b.mu.Lock()
	before := len(b.peers)
	b.mu.Unlock()
	text := strings.Repeat("x", 8192)
	for range 1500 {
		good.Notice("x.news", text)
	}
	ping("a peer that does not read")
	b.mu.Lock()
	defer b.mu.Unlock()
	if len(b.peers) != before-1 {
		t.Errorf("%d peers, had %d", len(b.peers), before)
	}
}
