//go:build !windows

package main

import (
	"os"
	"syscall"
)

// detached starts a process in its own session, so it outlives the one
// that started it.
func detached() *syscall.SysProcAttr { return &syscall.SysProcAttr{Setsid: true} }

// replaceWith runs argv in place of this process.
func replaceWith(argv []string) error { return syscall.Exec(argv[0], argv, os.Environ()) }
