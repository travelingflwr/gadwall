//go:build windows

package main

import (
	"os"
	"os/exec"
	"syscall"
)

// detached starts a process with no console of its own, so it outlives the
// one that started it.
func detached() *syscall.SysProcAttr {
	return &syscall.SysProcAttr{CreationFlags: 0x00000008 | 0x00000200} // DETACHED_PROCESS | CREATE_NEW_PROCESS_GROUP
}

// replaceWith runs argv and waits for it: Windows can't replace a process.
func replaceWith(argv []string) error {
	cmd := exec.Command(argv[0], argv[1:]...)
	cmd.Stdin, cmd.Stdout, cmd.Stderr = os.Stdin, os.Stdout, os.Stderr
	return cmd.Run()
}
