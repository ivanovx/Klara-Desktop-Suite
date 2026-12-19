// podctl talks to appd from a terminal.
package main

import (
	"context"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"os"
	"os/signal"
	"path/filepath"
	"text/tabwriter"
	"time"

	"klara/pod/internal/bus"
)

const usage = `podctl — AppImage apps of Klara

  podctl list                              installed apps
  podctl ps                                running instances
  podctl install [-replace] <file>         copy an AppImage into ~/Applications
  podctl launch [-uri U] [-wayland W] [-mem MB] [-cpu WEIGHT] <package> [-- args…]
  podctl stop [-force] <package> [instance]
  podctl uninstall [-force] <package>
  podctl watch                             print events as they happen`

type app struct {
	PackageID string `json:"package_id"`
	Name      string `json:"name"`
	Version   string `json:"version"`
	FilePath  string `json:"file_path"`
	Instances []struct {
		ID     string `json:"instance_id"`
		PID    int    `json:"pid"`
		Mode   string `json:"mode"`
		Cgroup string `json:"cgroup"`
	} `json:"instances"`
}

func main() {
	if err := run(os.Args[1:]); err != nil {
		fmt.Fprintln(os.Stderr, "podctl:", err)
		os.Exit(1)
	}
}

func run(args []string) error {
	if len(args) == 0 {
		return errors.New("no command\n" + usage)
	}
	cmd := args[0]
	fs := flag.NewFlagSet(cmd, flag.ExitOnError)
	fs.Usage = func() { fmt.Fprintln(os.Stderr, usage) }
	replace := fs.Bool("replace", false, "")
	force := fs.Bool("force", false, "")
	uri := fs.String("uri", "", "")
	wayland := fs.String("wayland", os.Getenv("WAYLAND_DISPLAY"), "")
	mem := fs.Int("mem", 0, "")
	cpu := fs.Int("cpu", 0, "")
	fs.Parse(args[1:])
	rest := fs.Args()
	need := func(n int) error {
		if len(rest) < n {
			return errors.New("missing argument\n" + usage)
		}
		return nil
	}

	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt)
	defer stop()
	c, err := bus.Dial(bus.SocketPath(), func(m *bus.Message) {
		fmt.Printf("%s %-22s %s\n", time.Now().Format("15:04:05.000"), m.Topic, m.Payload)
	}, nil)
	if err != nil {
		return fmt.Errorf("the bus is not running: %w", err)
	}
	defer c.Close()
	ask := func(topic string, payload, out any) error {
		ctx, cancel := context.WithTimeout(ctx, 2*time.Minute)
		defer cancel()
		return c.Request(ctx, topic, payload, out)
	}

	switch cmd {
	case "list", "ps":
		var r struct{ Apps []app }
		if err := ask("app.list", struct{}{}, &r); err != nil {
			return err
		}
		w := tabwriter.NewWriter(os.Stdout, 0, 0, 2, ' ', 0)
		defer w.Flush()
		if cmd == "list" {
			fmt.Fprintln(w, "PACKAGE\tNAME\tVERSION\tRUNNING\tFILE")
		} else {
			fmt.Fprintln(w, "PACKAGE\tINSTANCE\tPID\tMODE\tCGROUP")
		}
		for _, a := range r.Apps {
			if cmd == "list" {
				fmt.Fprintf(w, "%s\t%s\t%s\t%d\t%s\n", a.PackageID, a.Name, a.Version, len(a.Instances), a.FilePath)
				continue
			}
			for _, i := range a.Instances {
				fmt.Fprintf(w, "%s\t%s\t%d\t%s\t%s\n", a.PackageID, i.ID, i.PID, i.Mode, i.Cgroup)
			}
		}
		return nil
	case "install":
		if err := need(1); err != nil {
			return err
		}
		path, err := filepath.Abs(rest[0])
		if err != nil {
			return err
		}
		var a app
		if err := ask("app.install", map[string]any{"source_path": path, "replace": *replace}, &a); err != nil {
			return err
		}
		fmt.Printf("%s %s installed as %s\n", a.Name, a.Version, a.PackageID)
		return nil
	case "launch":
		if err := need(1); err != nil {
			return err
		}
		extra := rest[1:]
		if len(extra) > 0 && extra[0] == "--" {
			extra = extra[1:]
		}
		var r json.RawMessage
		if err := ask("app.launch", map[string]any{"package_id": rest[0], "args": extra, "uri": *uri,
			"wayland_display": *wayland, "limits": map[string]int{"memory_max_mb": *mem, "cpu_weight": *cpu}}, &r); err != nil {
			return err
		}
		fmt.Println(string(r))
		return nil
	case "stop", "uninstall":
		if err := need(1); err != nil {
			return err
		}
		p := map[string]any{"package_id": rest[0], "force": *force}
		if len(rest) > 1 {
			p["instance_id"] = rest[1]
		}
		return ask("app."+cmd, p, nil)
	case "watch":
		if err := c.Subscribe(ctx, "app.*", "catalog.*", "window.*"); err != nil {
			return err
		}
		select {
		case <-ctx.Done():
			return nil
		case <-c.Done():
			return bus.ErrClosed
		}
	}
	return errors.New("unknown command " + cmd + "\n" + usage)
}
