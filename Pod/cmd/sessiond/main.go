// sessiond looks after the login session: lock screen, power, accounts.
package main

import (
	"context"
	"log"
	"os"
	"os/signal"
	"syscall"

	"golang.org/x/sys/unix"

	"klara/pod/internal/bus"
	"klara/pod/internal/session"
)

func main() {
	log.SetFlags(0)
	log.SetPrefix("sessiond: ")
	// Passwords pass through: no core dumps, no ptrace by other processes.
	unix.Prctl(unix.PR_SET_DUMPABLE, 0, 0, 0, 0)
	s, err := session.New(bus.SocketPath())
	if err != nil {
		log.Fatal(err)
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	if err := s.Run(ctx); err != nil {
		log.Fatal(err)
	}
}
