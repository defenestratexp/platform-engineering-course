// Command spanconv converts spans to seconds and back.
//
//	spanconv 1w2d      prints 777600
//	spanconv -r 5400   prints 1h30m
package main

import (
	"flag"
	"fmt"
	"os"
	"strconv"
	"time"

	"example.com/span"
)

func main() {
	reverse := flag.Bool("r", false, "convert seconds to a span instead")
	flag.Parse()
	if flag.NArg() != 1 {
		fmt.Fprintln(os.Stderr, "usage: spanconv [-r] VALUE")
		os.Exit(2)
	}
	arg := flag.Arg(0)

	if *reverse {
		secs, err := strconv.ParseInt(arg, 10, 64)
		if err != nil {
			fmt.Fprintln(os.Stderr, "spanconv:", err)
			os.Exit(1)
		}
		fmt.Println(span.Format(time.Duration(secs) * time.Second))
		return
	}

	d, err := span.Parse(arg)
	if err != nil {
		fmt.Fprintln(os.Stderr, "spanconv:", err)
		os.Exit(1)
	}
	fmt.Println(int64(d / time.Second))
}
