// One binary that depends on v1 and v2 at once, as happens when two libraries in the same
// build pick different majors. Only possible because v2 has its own module path.
package main

import (
	"fmt"

	v1 "go.example.com/shipit"
	v2 "go.example.com/shipit/v2"
)

func main() { fmt.Println(v1.Version, v2.Version) }
