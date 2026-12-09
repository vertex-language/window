// The same window loop, without async.

package main

import "window"
import { Window, WindowOptions, Event } from "window"

func main() -> window.Result<()> {
    let win = Window.openBlocking(WindowOptions.new().withTitle("Vertex"))?
    while let Some(event) = win.nextBlocking() {
        match event {
            Event.CloseRequested => break
            Event.Focused(focused) => println("focused: {focused}")
            _ => {}
        }
    }
    Ok(())
}
