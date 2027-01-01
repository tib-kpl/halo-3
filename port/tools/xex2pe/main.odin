package main

import "core:os"
import xex2pe "cli"

main :: proc() {
	xex2pe.run(os.args[1:])
}
