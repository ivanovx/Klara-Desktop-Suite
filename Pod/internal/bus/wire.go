// Package bus is the ttbus protocol: framing, messages, broker and client.
//
// A frame is a 4-byte big-endian length followed by one JSON message. All
// traffic goes over one Unix socket ($TTBUS_SOCK, default
// $XDG_RUNTIME_DIR/ttbus.sock).
package bus

import (
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
)

// MaxFrame bounds one message, so a broken peer cannot exhaust memory.
const MaxFrame = 1 << 20

const (
	TypeNotice    = "notice"    // one-way event, delivered to subscribers
	TypeRequest   = "request"   // command, routed to the peer that offers it
	TypeReply     = "reply"     // success answer, same id as the request
	TypeError     = "error"     // failure answer, same id as the request
	TypeSubscribe = "subscribe" // payload {"patterns": [...]}
	TypeOffer     = "offer"     // payload {"patterns": [...]}
)

// Error is a failure with a stable machine-readable code.
type Error struct {
	Code    string          `json:"code"`
	Message string          `json:"message"`
	Detail  json.RawMessage `json:"detail,omitempty"`
}

func (e *Error) Error() string { return e.Code + ": " + e.Message }

// Errorf makes a bus error with a code.
func Errorf(code, format string, args ...any) *Error {
	return &Error{Code: code, Message: fmt.Sprintf(format, args...)}
}

// AsError converts any error to a bus error ("internal" if it has no code).
func AsError(err error) *Error {
	var e *Error
	if errors.As(err, &e) {
		return e
	}
	return &Error{Code: "internal", Message: err.Error()}
}

// Sender is who sent a message; filled in by the broker, never trusted from
// the peer. PackageID is set when the peer runs inside an app's cgroup.
type Sender struct {
	PID        int    `json:"pid"`
	PackageID  string `json:"package_id,omitempty"`
	InstanceID string `json:"instance_id,omitempty"`
	SHA256     string `json:"sha256,omitempty"`
}

type Message struct {
	Type    string          `json:"type"`
	ID      uint64          `json:"id,omitempty"`
	Topic   string          `json:"topic,omitempty"`
	Scope   string          `json:"scope,omitempty"` // session | app | window | document
	Payload json.RawMessage `json:"payload,omitempty"`
	Error   *Error          `json:"error,omitempty"`
	Sender  *Sender         `json:"sender,omitempty"`
}

type patterns struct {
	Patterns []string `json:"patterns"`
}

func ReadMessage(r io.Reader) (*Message, error) {
	var head [4]byte
	if _, err := io.ReadFull(r, head[:]); err != nil {
		return nil, err
	}
	n := binary.BigEndian.Uint32(head[:])
	if n > MaxFrame {
		return nil, fmt.Errorf("frame of %d bytes is too large", n)
	}
	buf := make([]byte, n)
	if _, err := io.ReadFull(r, buf); err != nil {
		return nil, err
	}
	m := new(Message)
	return m, json.Unmarshal(buf, m)
}

func encode(m *Message) ([]byte, error) {
	body, err := json.Marshal(m)
	if err != nil {
		return nil, err
	}
	if len(body) > MaxFrame {
		return nil, fmt.Errorf("message of %d bytes is too large", len(body))
	}
	return append(binary.BigEndian.AppendUint32(nil, uint32(len(body))), body...), nil
}

// Match reports whether topic matches pattern: exact, "prefix.*" or "*".
func Match(pattern, topic string) bool {
	if pattern == "*" || pattern == topic {
		return true
	}
	p, ok := strings.CutSuffix(pattern, "*")
	return ok && strings.HasSuffix(p, ".") && strings.HasPrefix(topic, p)
}

// SocketPath is where the bus listens.
func SocketPath() string {
	if p := os.Getenv("TTBUS_SOCK"); p != "" {
		return p
	}
	dir := os.Getenv("XDG_RUNTIME_DIR")
	if dir == "" {
		dir = fmt.Sprintf("/run/user/%d", os.Getuid())
	}
	return filepath.Join(dir, "ttbus.sock")
}

// ParseScope extracts package and instance id from a cgroup path containing
// app-<package_id>-<instance_id>.scope (instance ids have no dash).
func ParseScope(cgroup string) (pkg, instance string, ok bool) {
	for _, part := range strings.Split(strings.TrimSpace(cgroup), "/") {
		s, found := strings.CutSuffix(part, ".scope")
		if !found {
			continue
		}
		if s, found = strings.CutPrefix(s, "app-klara.pod-"); !found {
			continue
		}
		if i := strings.LastIndexByte(s, '-'); i > 0 && i < len(s)-1 {
			return s[:i], s[i+1:], true
		}
	}
	return "", "", false
}
