// Several windows: each is its own loop, run side by side on the main
// thread with `task.join`, next to a watcher for system events.

package main

import "window"
import { Window, WindowOptions, Event, Key, NamedKey, LogicalSize, SystemEvent } from "window"
import "task"

async func main() -> window.Result<()> {
    let editor = Window.open(WindowOptions.new().withTitle("Editor")).await?
    let palette = Window.open(
        WindowOptions.new().withTitle("Palette").withSize(LogicalSize.new(320.0, 480.0))
    ).await?

    // The system watcher ends with the program: when both windows are done,
    // `select` returns.
    task.select(task.join(runEditor(editor), runPalette(palette)), watchSystem()).await
    Ok(())
}

async func runEditor(win: Window) {
    while let Some(event) = win.next().await {
        match event {
            Event.CloseRequested => return                // dropping `win` closes it
            Event.KeyDown(key) => match key.text {
                Some(text) => win.setTitle(format("Editor: typed {text}").asStr())
                None => {}
            }
            _ => {}
        }
    }
}

async func runPalette(win: Window) {
    while let Some(event) = win.next().await {
        match event {
            Event.CloseRequested => return
            Event.KeyDown(key) if key.key == Key.Named(NamedKey.Escape) => return
            _ => {}
        }
    }
}

async func watchSystem() {
    let events = window.events()
    while let Some(event) = events.next().await {
        match event {
            SystemEvent.ThemeChanged(theme) => println("system theme is now {theme:?}")
            SystemEvent.MonitorsChanged => println("{} monitors", window.monitors().len())
            SystemEvent.QuitRequested => println("quit requested (Cmd-Q): close the windows to exit")
            _ => {}
        }
    }
}
