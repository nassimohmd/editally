// Command trimtime-server is Trimtime's small team server. Macs send it one total
// per project and day; it shows the team where its time goes, by project.
package main

import (
	"context"
	"errors"
	"fmt"
	"log"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"strings"
	"syscall"
	"time"
	_ "time/tzdata"

	"trimtime/server/team"
)

const usage = `Usage:
  trimtime-server                 run the server
  trimtime-server devices         list the Macs that joined
  trimtime-server revoke <id>     stop a Mac from syncing (its time stays)
  trimtime-server allow <id>      let a revoked Mac join again
  trimtime-server remove <id>     delete a Mac and all the time it sent`

func env(name, fallback string) string {
	if v := strings.TrimSpace(os.Getenv(name)); v != "" {
		return v
	}
	return fallback
}

func main() {
	dir := env("DATA_DIR", "/data")
	if err := os.MkdirAll(dir, 0o700); err != nil {
		log.Fatal(err)
	}
	store, err := team.Open(filepath.Join(dir, "team.sqlite"))
	if err != nil {
		log.Fatal(err)
	}
	defer store.Close()

	if len(os.Args) > 1 && os.Args[1] != "serve" {
		if err := command(store, os.Args[1:]); err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(1)
		}
		return
	}

	cfg := team.Config{
		TeamKey:  env("TEAM_KEY", ""),
		Passcode: env("DASHBOARD_PASSCODE", ""),
		AIKey:    env("AI_KEY", ""),

		TrustedProxy: env("TRUSTED_PROXY", ""),
	}
	if err := cfg.Check(); err != nil {
		log.Fatal(err)
	}
	secret, err := team.Secret(dir)
	if err != nil {
		log.Fatal(err)
	}
	if cfg.AIKey == "" {
		log.Println("AI connector: off (set AI_KEY to turn it on)")
	}

	serve := func(name, addr string, h http.Handler) *http.Server {
		srv := &http.Server{Addr: addr, Handler: h, ReadHeaderTimeout: 10 * time.Second,
			ReadTimeout: 60 * time.Second, IdleTimeout: 2 * time.Minute}
		go func() {
			log.Printf("%s: listening on %s", name, addr)
			if err := srv.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
				log.Fatal(err)
			}
		}()
		return srv
	}
	// Two ports, so the dashboard can be published while sync stays private.
	sync := serve("sync", env("SYNC_ADDR", ":8092"), team.SyncHandler(store, cfg))
	web := serve("dashboard", env("WEB_ADDR", ":8093"), team.WebHandler(store, cfg, secret))

	stop := make(chan os.Signal, 1)
	signal.Notify(stop, os.Interrupt, syscall.SIGTERM)
	<-stop
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	_ = sync.Shutdown(ctx)
	_ = web.Shutdown(ctx)
}

func command(s *team.Store, args []string) error {
	if args[0] == "devices" {
		list, err := s.Devices()
		if err != nil {
			return err
		}
		for _, d := range list {
			state := "active"
			if d.Revoked {
				state = "revoked"
			}
			seen := "never"
			if d.LastSeen > 0 {
				seen = time.Unix(d.LastSeen, 0).Format("2006-01-02 15:04")
			}
			fmt.Printf("%s  %-8s  last sync %s  %s\n", d.ID, state, seen, d.Name)
		}
		return nil
	}
	if len(args) != 2 {
		return errors.New(usage)
	}
	switch args[0] {
	case "revoke":
		return s.SetRevoked(args[1], true)
	case "allow":
		return s.SetRevoked(args[1], false)
	case "remove":
		return s.RemoveDevice(args[1])
	}
	return errors.New(usage)
}
