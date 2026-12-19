package bus

import (
	"context"
	"path/filepath"
	"testing"
	"time"
)

func startBus(t *testing.T) (string, *Broker) {
	p := filepath.Join(t.TempDir(), "b.sock")
	l, err := Listen(p)
	if err != nil {
		t.Fatal(err)
	}
	b := NewBroker()
	go b.Serve(l)
	t.Cleanup(func() { l.Close() })
	return p, b
}

func dial(t *testing.T, p string, n func(*Message), r func(context.Context, *Message) (any, error)) *Client {
	t.Helper()
	c, err := Dial(p, n, r)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(c.Close)
	return c
}

func code(err error) string {
	if err == nil {
		return ""
	}
	return AsError(err).Code
}

func TestRouting(t *testing.T) {
	p, _ := startBus(t)
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	got := make(chan *Message, 4)
	sub := dial(t, p, func(m *Message) { got <- m }, nil)
	if err := sub.Subscribe(ctx, "app.*"); err != nil {
		t.Fatal(err)
	}
	prov := dial(t, p, nil, func(_ context.Context, m *Message) (any, error) {
		if m.Topic == "app.stop" {
			return nil, Errorf("not_running", "no")
		}
		return map[string]int{"n": 7}, nil
	})
	if err := prov.Offer(ctx, "app.list", "app.stop"); err != nil {
		t.Fatal(err)
	}
	var out struct{ N int }
	if err := sub.Request(ctx, "app.list", struct{}{}, &out); err != nil || out.N != 7 {
		t.Fatalf("%v %+v", err, out)
	}
	if c := code(sub.Request(ctx, "app.stop", struct{}{}, nil)); c != "not_running" {
		t.Errorf("error code %q", c)
	}
	if c := code(sub.Request(ctx, "app.nothing", struct{}{}, nil)); c != "no_provider" {
		t.Errorf("error code %q", c)
	}
	if c := code(sub.Offer(ctx, "app.list")); c != "offer_taken" {
		t.Errorf("error code %q", c)
	}
	prov.Notice("catalog.x", 1) // not subscribed
	prov.Notice("app.starting", 2)
	select {
	case m := <-got:
		if m.Topic != "app.starting" || m.Sender == nil {
			t.Errorf("%+v", m)
		}
	case <-ctx.Done():
		t.Fatal("no notice")
	}
}

func TestProviderGone(t *testing.T) {
	p, _ := startBus(t)
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	entered := make(chan bool)
	prov := dial(t, p, nil, func(ctx context.Context, _ *Message) (any, error) { entered <- true; <-ctx.Done(); return nil, nil })
	prov.Offer(ctx, "x.y")
	go func() { <-entered; prov.Close() }()
	if c := code(dial(t, p, nil, nil).Request(ctx, "x.y", 0, nil)); c != "provider_gone" {
		t.Errorf("code %q", c)
	}
}

func TestParseScope(t *testing.T) {
	pkg, iid, _ := ParseScope("/user.slice/user@1000.service/app.slice/app-klara.pod-org.x-paint-0a1b2c.scope")
	if pkg != "org.x-paint" || iid != "0a1b2c" {
		t.Errorf("%q %q", pkg, iid)
	}
	if pkg, _, ok := ParseScope("/user.slice/session-1.scope"); ok || pkg != "" {
		t.Errorf("%q", pkg)
	}
}
