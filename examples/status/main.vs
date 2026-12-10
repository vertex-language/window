// Background work: a worker sends updates over a channel and `task.select`
// waits on the window and the channel at once. The window never leaves the
// main thread.

package main

import "window"
import { Window, WindowOptions, Event } from "window"
import "channel"
import "task"
import "time"
import { Either } from "future"
import { Duration, Instant } from "time"

async func main() -> window.Result<()> {
    let win = Window.open(WindowOptions.new().withTitle("Status")).await?
    let (tx, rx) = channel.bounded<string>(16)
    let _worker = task.spawn(uptime(tx))                  // runs on a worker

    loop {
        match task.select(win.next(), rx.recv()).await {
            Either.Left(Some(Event.CloseRequested)) => break
            Either.Left(Some(_)) => {}
            Either.Left(None) => break                    // the window is gone
            Either.Right(Ok(status)) => win.setTitle(&status)
            Either.Right(Err(_)) => break                 // the worker stopped
        }
    }
    Ok(())
}

async func uptime(tx: channel.Sender<string>) {
    let start = Instant.now()
    loop {
        time.sleep(Duration.fromSecs(1)).await
        let secs = start.elapsed().asSecs()
        match tx.send(format("Up {secs}s")).await {
            Ok(_) => {}
            Err(_) => return                              // the window closed
        }
    }
}
