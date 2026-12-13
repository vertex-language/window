// A render loop: `nextFrame` waits for the display, input is drained
// without waiting, and each frame clears the window's `CAMetalLayer` (from
// `window/raw`) to a color that drifts with time.

package main

import "window"
import { Window, WindowOptions, Event, Key, NamedKey } from "window"
import { WindowHandle } from "window/raw"
@cfg(target_os = "macos")
import { AutoreleasePool } from "darwin/objc"
@cfg(target_os = "macos")
import { CAMetalDrawable } from "darwin/quartzcore"
@cfg(target_os = "macos")
import { MTLDevice, MTLCommandQueue, MTLCommandBuffer, MTLClearColor } from "darwin/metal"
import { Instant } from "time"

@cfg(target_os = "macos")
async func main() -> window.Result<()> {
    let win = Window.open(WindowOptions.new().withTitle("Render")).await?
    let layer = match win.windowHandle() {
        WindowHandle.AppKit { metalLayer, .. } => metalLayer
        _ => {
            eprintln("this example draws with Metal, on macOS")
            return Ok(())
        }
    }
    let device = MTLDevice.systemDefault().expect("no Metal device")
    let queue = MTLDevice.newCommandQueue(&device).expect("no command queue")
    unsafe { CAMetalDrawable.attachLayer(layer, &device) }

    let start = Instant.now()
    var frames: uint64 = 0
    loop {
        let frame = win.nextFrame().await
        while let Some(event) = win.tryNext() {
            match event {
                Event.CloseRequested => return Ok(())
                Event.KeyDown(key) if key.key == Key.Named(NamedKey.Escape) => return Ok(())
                _ => {}
            }
        }
        let t = frame.time.durationSince(start).asSecsF64()
        let _pool = AutoreleasePool.new()
        match unsafe { CAMetalDrawable.next(layer) } {
            Some(drawable) => {
                let buf = MTLCommandQueue.commandBuffer(&queue).expect("no command buffer")
                let color = MTLClearColor.new(
                    0.5 + 0.5 * t.sin(),
                    0.5 + 0.5 * (t + 2.1).sin(),
                    0.5 + 0.5 * (t + 4.2).sin(),
                    1.0,
                )
                MTLCommandBuffer.clear(&buf, &drawable, color)
                MTLCommandBuffer.present(&buf, &drawable)
                MTLCommandBuffer.commit(&buf)
            }
            None => {}
        }
        frames += 1
        if frames % 120 == 0 {
            println("{frames} frames, {:.1} ms apart", frame.interval.asSecsF64() * 1000.0)
        }
    }
}

@cfg(not(target_os = "macos"))
func main() {
    eprintln("this example draws with Metal, on macOS")
}
