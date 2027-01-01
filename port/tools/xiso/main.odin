package main

import "core:os"
import xiso "cli"

main :: proc() {
	xiso.run(os.args[1:])
}
