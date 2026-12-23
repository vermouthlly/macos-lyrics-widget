package main

import (
	"log"
	"net/http"
	"os"
	"time"

	"private-radio/internal/agent"
)

func main() {
	rootDir, err := os.Getwd()
	if err != nil {
		log.Fatal(err)
	}

	localServer := agent.NewServer(agent.Config{RootDir: rootDir}, agent.NewMacOSDesktopSampler())
	addr := "127.0.0.1:8787"

	mux := http.NewServeMux()
	mux.Handle("/v1/local/", localServer.Handler())

	httpServer := &http.Server{
		Addr:              addr,
		Handler:           mux,
		ReadHeaderTimeout: 10 * time.Second,
	}

	log.Printf("private-radio agent listening on %s", addr)
	log.Fatal(httpServer.ListenAndServe())
}
