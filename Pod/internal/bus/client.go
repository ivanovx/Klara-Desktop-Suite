package bus

import (
	"context"
	"encoding/json"
	"errors"
	"net"
	"sync"
)

var ErrClosed = errors.New("bus connection closed")

// Client is one connection to the bus.
type Client struct {
	conn net.Conn
	wmu  sync.Mutex

	mu      sync.Mutex
	next    uint64
	waiting map[uint64]chan *Message
	done    chan struct{}

	onNotice  func(*Message)
	onRequest func(context.Context, *Message) (any, error)
}

// Dial connects. onNotice runs on the reader goroutine (keep it short and
// never call Request from it); onRequest runs in its own goroutine per call.
func Dial(path string, onNotice func(*Message), onRequest func(context.Context, *Message) (any, error)) (*Client, error) {
	conn, err := net.Dial("unix", path)
	if err != nil {
		return nil, err
	}
	c := &Client{conn: conn, waiting: map[uint64]chan *Message{}, done: make(chan struct{}), onNotice: onNotice, onRequest: onRequest}
	go c.read()
	return c, nil
}

func (c *Client) Close()                { c.conn.Close() }
func (c *Client) Done() <-chan struct{} { return c.done }

func (c *Client) read() {
	ctx, cancel := context.WithCancel(context.Background())
	defer func() { cancel(); c.conn.Close(); close(c.done) }()
	for {
		m, err := ReadMessage(c.conn)
		if err != nil {
			return
		}
		switch m.Type {
		case TypeReply, TypeError:
			c.mu.Lock()
			ch := c.waiting[m.ID]
			delete(c.waiting, m.ID)
			c.mu.Unlock()
			if ch != nil {
				ch <- m
			}
		case TypeNotice:
			if c.onNotice != nil {
				c.onNotice(m)
			}
		case TypeRequest:
			go c.serve(ctx, m)
		}
	}
}

func (c *Client) serve(ctx context.Context, m *Message) {
	out := &Message{Type: TypeReply, ID: m.ID}
	var v any
	var err error = Errorf("no_provider", "not served here")
	if c.onRequest != nil {
		v, err = c.onRequest(ctx, m)
	}
	if err == nil {
		out.Payload, err = json.Marshal(v)
	}
	if err != nil {
		out = &Message{Type: TypeError, ID: m.ID, Error: AsError(err)}
	}
	c.write(out)
}

func (c *Client) write(m *Message) error {
	frame, err := encode(m)
	if err != nil {
		return err
	}
	c.wmu.Lock()
	defer c.wmu.Unlock()
	_, err = c.conn.Write(frame)
	return err
}

func (c *Client) Notice(topic string, payload any) error {
	b, err := json.Marshal(payload)
	if err != nil {
		return err
	}
	return c.write(&Message{Type: TypeNotice, Topic: topic, Scope: "session", Payload: b})
}

func (c *Client) call(ctx context.Context, m *Message, out any) error {
	ch := make(chan *Message, 1)
	c.mu.Lock()
	c.next++
	m.ID = c.next
	c.waiting[m.ID] = ch
	c.mu.Unlock()
	defer func() { c.mu.Lock(); delete(c.waiting, m.ID); c.mu.Unlock() }()
	if err := c.write(m); err != nil {
		return err
	}
	select {
	case r := <-ch:
		if r.Error != nil {
			return r.Error
		}
		if out != nil && len(r.Payload) > 0 {
			return json.Unmarshal(r.Payload, out)
		}
		return nil
	case <-c.done:
		return ErrClosed
	case <-ctx.Done():
		return ctx.Err()
	}
}

// Request calls the provider of topic and decodes its reply into out.
func (c *Client) Request(ctx context.Context, topic string, payload, out any) error {
	b, err := json.Marshal(payload)
	if err != nil {
		return err
	}
	return c.call(ctx, &Message{Type: TypeRequest, Topic: topic, Scope: "session", Payload: b}, out)
}

func (c *Client) Subscribe(ctx context.Context, list ...string) error {
	b, _ := json.Marshal(patterns{list})
	return c.call(ctx, &Message{Type: TypeSubscribe, Payload: b}, nil)
}

func (c *Client) Offer(ctx context.Context, list ...string) error {
	b, _ := json.Marshal(patterns{list})
	return c.call(ctx, &Message{Type: TypeOffer, Payload: b}, nil)
}
