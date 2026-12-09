// One window: open it, handle events until it's closed or Escape is pressed.

package main

import "window"
import { Window, WindowOptions, Event, Key, NamedKey, LogicalSize } from "window"

async func main() -> window.Result<()> {
    let win = Window.open(
        WindowOptions.new()
            .withTitle("Vertex")
            .withSize(LogicalSize.new(1280.0, 720.0))
    ).await?

    while let Some(event) = win.next().await {
        match &event {
            Event.CloseRequested => break
            Event.KeyDown(key) if key.key == Key.Named(NamedKey.Escape) => break
            Event.Resized(size) => println("resized to {}x{} pixels", size.width, size.height)
            Event.PointerDown(p) => println("pressed {:?} at {:?}", p.button, p.position)
            Event.KeyDown(key) => match &key.text {
                Some(text) => println("typed {text:?}")
                None => println("pressed {:?}", key.key)
            }
            _ => {}
        }
    }
    Ok(())
}
