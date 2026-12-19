// ttbusd is the session message bus of Klara.
package main

import (
	"log"
	"os"
	"os/signal"
	"syscall"

	"klara/pod/internal/bus"
)

func main() {
	log.SetFlags(0)
	log.SetPrefix("ttbusd: ")
	path := bus.SocketPath()
	l, err := bus.Listen(path)
	if err != nil {
		log.Fatal(err)
	}
	sig := make(chan os.Signal, 1)
	signal.Notify(sig, syscall.SIGINT, syscall.SIGTERM)
	go func() { <-sig; l.Close() }()
	log.Printf("listening on %s", path)
	if err := bus.NewBroker().Serve(l); err != nil {
		log.Fatal(err)
	}
}
