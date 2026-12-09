// The clipboard, file dialogs and message dialogs. Press O to open a file,
// S to save, C to copy the window title, Q to ask before quitting.

package main

import "window"
import { Window, WindowOptions, Event, Key } from "window"
import "window/clipboard"
import { FileDialog, MessageDialog, MessageLevel, MessageButtons, MessageResult } from "window/dialog"

async func main() -> window.Result<()> {
    let win = Window.open(WindowOptions.new().withTitle("Dialogs: O open, S save, C copy, Q quit")).await?

    while let Some(event) = win.next().await {
        match event {
            Event.CloseRequested => {
                if confirmQuit(&win).await? {
                    break
                }
            }
            Event.KeyDown(key) => match &key.key {
                Key.Character(c) if c.asStr() == "o" => {
                    let path = FileDialog.new()
                        .withTitle("Open Project")
                        .withFilter("Vertex", &["vs"])
                        .withParent(&win)                 // a sheet on macOS
                        .pickFile().await?
                    println("picked {path:?}")
                }
                Key.Character(c) if c.asStr() == "s" => {
                    let path = FileDialog.new().withFileName("untitled.vs").withParent(&win).saveFile().await?
                    println("save to {path:?}")
                }
                Key.Character(c) if c.asStr() == "c" => {
                    clipboard.writeText(win.title().asStr()).await?
                    println("clipboard: {:?}", clipboard.readText().await?)
                }
                Key.Character(c) if c.asStr() == "q" => {
                    if confirmQuit(&win).await? {
                        break
                    }
                }
                _ => {}
            }
            _ => {}
        }
    }
    Ok(())
}

async func confirmQuit(win: &Window) -> window.Result<bool> {
    let answer = MessageDialog.new()
        .withTitle("Quit?")
        .withDescription("Unsaved edits will be lost.")
        .withLevel(MessageLevel.Warning)
        .withButtons(MessageButtons.YesNo)
        .withParent(win)
        .show().await?
    Ok(answer == MessageResult.Yes)
}
