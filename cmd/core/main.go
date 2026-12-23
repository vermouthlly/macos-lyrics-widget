package main

import (
	"log"
	"net/http"
	"time"

	"private-radio/internal/core"
)

func main() {
	server := core.NewServer()
	addr := "127.0.0.1:8080"
	httpServer := &http.Server{
		Addr:              addr,
		Handler:           server.Handler(),
		ReadHeaderTimeout: 10 * time.Second,
	}
	log.Printf("private-radio core listening on %s", addr)
	log.Fatal(httpServer.ListenAndServe())
}
