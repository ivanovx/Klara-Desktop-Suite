package bus

import (
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"net"
	"os"
	"strings"
	"sync"

	"golang.org/x/sys/unix"
)

// Topics only the session itself (shell, appd) may speak for. A process in
// an app's cgroup may listen to them but not publish, offer or command them.
var reserved = []string{"account.", "app.", "catalog.", "window.", "session.", "theme."}

func isReserved(topic string) bool {
	for _, p := range reserved {
		if strings.HasPrefix(topic, p) || topic == p+"*" {
			return true
		}
	}
	return topic == "*"
}

type peer struct {
	conn   net.Conn
	sender Sender
	out    chan []byte
	once   sync.Once

	subs   []string // guarded by Broker.mu
	offers []string
}

func (p *peer) close() { p.once.Do(func() { p.conn.Close(); close(p.out) }) }

type route struct {
	from     *peer
	provider *peer
	id       uint64
}

// Broker routes notices to subscribers and requests to providers.
type Broker struct {
	mu      sync.Mutex
	peers   map[*peer]bool
	pending map[uint64]route
	nextID  uint64
	digests map[string]string // instance id → sha256, told by appd
}

func NewBroker() *Broker {
	return &Broker{peers: map[*peer]bool{}, pending: map[uint64]route{}, digests: map[string]string{}}
}

// Listen opens the bus socket (mode 0600), replacing a stale one. A live
// bus on the same path is an error.
func Listen(path string) (net.Listener, error) {
	if c, err := net.Dial("unix", path); err == nil {
		c.Close()
		return nil, fmt.Errorf("a bus is already running on %s", path)
	}
	if fi, err := os.Lstat(path); err == nil {
		if fi.Mode()&os.ModeSocket == 0 {
			return nil, fmt.Errorf("%s exists and is not a socket", path)
		}
		os.Remove(path)
	}
	old := unix.Umask(0o177)
	defer unix.Umask(old)
	return net.Listen("unix", path)
}

func (b *Broker) Serve(l net.Listener) error {
	for {
		c, err := l.Accept()
		if err != nil {
			if errors.Is(err, net.ErrClosed) {
				return nil
			}
			return err
		}
		go b.handle(c.(*net.UnixConn))
	}
}

// identify reads the peer's credentials from the kernel (SO_PEERCRED) and
// its app identity from its cgroup.
func identify(c *net.UnixConn) (Sender, error) {
	raw, err := c.SyscallConn()
	if err != nil {
		return Sender{}, err
	}
	var cred *unix.Ucred
	var credErr error
	if err := raw.Control(func(fd uintptr) {
		cred, credErr = unix.GetsockoptUcred(int(fd), unix.SOL_SOCKET, unix.SO_PEERCRED)
	}); err != nil {
		return Sender{}, err
	}
	if credErr != nil {
		return Sender{}, credErr
	}
	if int(cred.Uid) != os.Getuid() {
		return Sender{}, fmt.Errorf("uid %d is not the session user", cred.Uid)
	}
	cg, err := os.ReadFile(fmt.Sprintf("/proc/%d/cgroup", cred.Pid))
	if err != nil {
		// Fail closed: without a cgroup we cannot tell an app from the shell.
		return Sender{}, err
	}
	s := Sender{PID: int(cred.Pid)}
	s.PackageID, s.InstanceID, _ = ParseScope(string(cg))
	return s, nil
}

func (b *Broker) handle(c *net.UnixConn) {
	sender, err := identify(c)
	if err != nil {
		log.Printf("rejected peer: %v", err)
		c.Close()
		return
	}
	p := &peer{conn: c, sender: sender, out: make(chan []byte, 512)}
	b.mu.Lock()
	b.peers[p] = true
	b.mu.Unlock()
	go func() {
		for frame := range p.out {
			if _, err := c.Write(frame); err != nil {
				c.Close()
				for range p.out { // drain until closed
				}
				return
			}
		}
	}()
	for {
		m, err := ReadMessage(c)
		if err != nil {
			break
		}
		b.mu.Lock()
		b.dispatch(p, m)
		b.mu.Unlock()
	}
	b.mu.Lock()
	b.drop(p)
	b.mu.Unlock()
}

// drop forgets a peer and fails the requests it was serving. Locked.
func (b *Broker) drop(p *peer) {
	if !b.peers[p] {
		return
	}
	delete(b.peers, p)
	p.close()
	for id, r := range b.pending {
		if r.from == p {
			delete(b.pending, id)
		} else if r.provider == p {
			delete(b.pending, id)
			b.send(r.from, &Message{Type: TypeError, ID: r.id, Error: Errorf("provider_gone", "the service stopped")})
		}
	}
}

// send queues a message; a peer that does not read is disconnected rather
// than allowed to block the bus. Locked.
func (b *Broker) send(p *peer, m *Message) {
	if !b.peers[p] {
		return
	}
	frame, err := encode(m)
	if err != nil {
		log.Printf("drop message %s: %v", m.Topic, err)
		return
	}
	select {
	case p.out <- frame:
	default:
		log.Printf("peer %d does not read, disconnecting", p.sender.PID)
		b.drop(p)
	}
}

func (b *Broker) fail(p *peer, id uint64, e *Error) {
	b.send(p, &Message{Type: TypeError, ID: id, Error: e})
}

func anyMatch(list []string, topic string) bool {
	for _, x := range list {
		if Match(x, topic) {
			return true
		}
	}
	return false
}

func (b *Broker) dispatch(p *peer, m *Message) {
	isApp := p.sender.PackageID != ""
	sender := p.sender
	sender.SHA256 = b.digests[sender.InstanceID]
	switch m.Type {
	case TypeSubscribe, TypeOffer:
		var pat patterns
		if err := json.Unmarshal(m.Payload, &pat); err != nil {
			b.fail(p, m.ID, Errorf("bad_request", "patterns expected"))
			return
		}
		if m.Type == TypeSubscribe {
			p.subs = append(p.subs, pat.Patterns...)
		} else {
			for _, topic := range pat.Patterns {
				if isApp && isReserved(topic) {
					b.fail(p, m.ID, Errorf("denied", "apps may not offer %s", topic))
					return
				}
				for q := range b.peers {
					if q != p && anyMatch(q.offers, topic) {
						b.fail(p, m.ID, Errorf("offer_taken", "%s already has a provider", topic))
						return
					}
				}
			}
			p.offers = append(p.offers, pat.Patterns...)
		}
		b.send(p, &Message{Type: TypeReply, ID: m.ID})

	case TypeNotice:
		if isApp && isReserved(m.Topic) {
			log.Printf("denied notice %s from %s", m.Topic, sender.PackageID)
			return
		}
		// appd binds an instance to the digest of its AppImage.
		if m.Topic == "app.bound" {
			var v struct {
				InstanceID string `json:"instance_id"`
				SHA256     string `json:"sha256"`
			}
			if json.Unmarshal(m.Payload, &v) == nil {
				b.digests[v.InstanceID] = v.SHA256
			}
		} else if m.Topic == "app.exited" {
			var v struct {
				InstanceID string `json:"instance_id"`
			}
			if json.Unmarshal(m.Payload, &v) == nil {
				delete(b.digests, v.InstanceID)
			}
		}
		fwd := &Message{Type: TypeNotice, Topic: m.Topic, Scope: m.Scope, Payload: m.Payload, Sender: &sender}
		for q := range b.peers {
			if q != p && anyMatch(q.subs, m.Topic) {
				b.send(q, fwd)
			}
		}

	case TypeRequest:
		if isApp && isReserved(m.Topic) && m.Topic != "app.list" {
			b.fail(p, m.ID, Errorf("denied", "%s may not call %s", sender.PackageID, m.Topic))
			return
		}
		for q := range b.peers {
			if anyMatch(q.offers, m.Topic) {
				b.nextID++
				b.pending[b.nextID] = route{from: p, provider: q, id: m.ID}
				b.send(q, &Message{Type: TypeRequest, ID: b.nextID, Topic: m.Topic, Scope: m.Scope, Payload: m.Payload, Sender: &sender})
				return
			}
		}
		b.fail(p, m.ID, Errorf("no_provider", "nothing offers %s", m.Topic))

	case TypeReply, TypeError:
		r, ok := b.pending[m.ID]
		if !ok || r.provider != p {
			return // late, or an answer to someone else's request
		}
		delete(b.pending, m.ID)
		b.send(r.from, &Message{Type: m.Type, ID: r.id, Payload: m.Payload, Error: m.Error, Sender: &sender})

	default:
		b.fail(p, m.ID, Errorf("bad_request", "unknown message type %q", m.Type))
	}
}
