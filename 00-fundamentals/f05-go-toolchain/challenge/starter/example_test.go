package span_test

import (
	"fmt"

	"example.com/span"
)

func ExampleParse() {
	d, err := span.Parse("1d12h")
	if err != nil {
		fmt.Println("error:", err)
		return
	}
	fmt.Println(d)
	// Output: 36h0m0s
}

func ExampleFormat() {
	d, _ := span.Parse("90m")
	fmt.Println(span.Format(d))
	// Output: 1h30m
}
