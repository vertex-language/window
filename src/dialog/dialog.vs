// Native file and message dialogs (`window/dialog`).
//
// The async forms keep the event loop running while the dialog is up, so
// other windows keep drawing and tasks keep running; with `withParent` the
// dialog is a sheet on that window (macOS) or owned by it. The blocking forms
// wait on the main thread and keep the OS loop running too.
//
// ```vertex
// let path = FileDialog.new()
//     .withTitle("Open Project")
//     .withFilter("Vertex", &["vs"])
//     .withParent(&win)
//     .pickFile().await?
// ```

package dialog

import { Path } from "path"
import "task"
import {
    Window, WindowId, Result,
    FileMode, FileRequest, AlertLevel, AlertRequest, platformFileDialog, platformAlert,
} from "window"

/// Files a `FileDialog` offers, by extension.
@derive(Clone, PartialEq, Eq, Debug)
public struct FileFilter {
    public name: string
    public extensions: Vec<string>
}

implement FileFilter {
    public func new(name: &string, extensions: &[&string]) -> FileFilter {
        var exts: Vec<string> = Vec.withCapacity(extensions.len())
        for e in extensions {
            exts.push(String.from(*e))
        }
        FileFilter { name: String.from(name), extensions: exts }
    }
}

/// Open and save dialogs.
@derive(Clone, Debug)
public struct FileDialog {
    title: Option<string>
    directory: Option<Path>
    fileName: Option<string>
    filters: Vec<FileFilter>
    parent: Option<WindowId>
}

implement FileDialog {
    public func new() -> FileDialog {
        FileDialog { title: None, directory: None, fileName: None, filters: Vec.new(), parent: None }
    }

    public func withTitle(var self, title: &string) -> FileDialog {
        self.title = Some(String.from(title))
        self
    }

    /// The folder it opens in.
    public func withDirectory(var self, directory: Path) -> FileDialog {
        self.directory = Some(directory)
        self
    }

    /// The suggested name, for `saveFile`.
    public func withFileName(var self, name: &string) -> FileDialog {
        self.fileName = Some(String.from(name))
        self
    }

    /// Offers only files with these extensions (without the dot).
    public func withFilter(var self, name: &string, extensions: &[&string]) -> FileDialog {
        self.filters.push(FileFilter.new(name, extensions))
        self
    }

    /// Shows the dialog as a sheet on `parent` (macOS) or owned by it.
    public func withParent(var self, parent: &Window) -> FileDialog {
        self.parent = Some(parent.id())
        self
    }

    public func title(&self) -> Option<&string> {
        match &self.title {
            Some(t) => Some(t.asStr())
            None => None
        }
    }

    public func filters(&self) -> &[FileFilter] { self.filters.asSlice() }

    /// One existing file, or `None` if cancelled.
    public async func pickFile(&self) -> Result<Option<Path>> {
        let paths = platformFileDialog(self.request(FileMode.OpenFile)).await?
        Ok(firstPath(paths))
    }

    /// Any number of existing files; empty if cancelled.
    public async func pickFiles(&self) -> Result<Vec<Path>> {
        let paths = platformFileDialog(self.request(FileMode.OpenFiles)).await?
        Ok(toPaths(paths))
    }

    /// One folder, or `None` if cancelled.
    public async func pickFolder(&self) -> Result<Option<Path>> {
        let paths = platformFileDialog(self.request(FileMode.OpenFolder)).await?
        Ok(firstPath(paths))
    }

    /// Where to save, or `None` if cancelled. The OS asks before replacing a
    /// file.
    public async func saveFile(&self) -> Result<Option<Path>> {
        let paths = platformFileDialog(self.request(FileMode.Save)).await?
        Ok(firstPath(paths))
    }

    public func pickFileBlocking(&self) -> Result<Option<Path>> {
        task.blockOn(self.pickFile())
    }

    public func pickFilesBlocking(&self) -> Result<Vec<Path>> {
        task.blockOn(self.pickFiles())
    }

    public func pickFolderBlocking(&self) -> Result<Option<Path>> {
        task.blockOn(self.pickFolder())
    }

    public func saveFileBlocking(&self) -> Result<Option<Path>> {
        task.blockOn(self.saveFile())
    }

    func request(&self, mode: FileMode) -> FileRequest {
        var extensions: Vec<string> = Vec.new()
        for f in self.filters.iter() {
            for e in f.extensions.iter() {
                extensions.push(e.clone())
            }
        }
        FileRequest {
            mode,
            title: self.title.clone(),
            directory: match &self.directory {
                Some(p) => Some(String.from(p.asStr()))
                None => None
            },
            fileName: self.fileName.clone(),
            extensions,
            parent: self.parent,
        }
    }
}

func firstPath(paths: Vec<string>) -> Option<Path> {
    for p in paths {
        return Some(Path.fromString(p))
    }
    None
}

func toPaths(paths: Vec<string>) -> Vec<Path> {
    var out: Vec<Path> = Vec.withCapacity(paths.len())
    for p in paths {
        out.push(Path.fromString(p))
    }
    out
}

@derive(Clone, Copy, PartialEq, Eq, Debug)
public enum MessageLevel {
    Info
    Warning
    Error
}

@derive(Clone, Copy, PartialEq, Eq, Debug)
public enum MessageButtons {
    Ok
    OkCancel
    YesNo
    YesNoCancel
}

/// The button chosen.
@derive(Clone, Copy, PartialEq, Eq, Debug)
public enum MessageResult {
    Ok
    Cancel
    Yes
    No
}

/// Alerts and confirmations.
@derive(Clone, Debug)
public struct MessageDialog {
    title: string
    description: string
    level: MessageLevel
    buttons: MessageButtons
    parent: Option<WindowId>
}

implement MessageDialog {
    public func new() -> MessageDialog {
        MessageDialog {
            title: String.new(),
            description: String.new(),
            level: MessageLevel.Info,
            buttons: MessageButtons.Ok,
            parent: None,
        }
    }

    public func withTitle(var self, title: &string) -> MessageDialog {
        self.title = String.from(title)
        self
    }

    public func withDescription(var self, description: &string) -> MessageDialog {
        self.description = String.from(description)
        self
    }

    public func withLevel(var self, level: MessageLevel) -> MessageDialog {
        self.level = level
        self
    }

    public func withButtons(var self, buttons: MessageButtons) -> MessageDialog {
        self.buttons = buttons
        self
    }

    /// Shows the alert as a sheet on `parent` (macOS) or owned by it.
    public func withParent(var self, parent: &Window) -> MessageDialog {
        self.parent = Some(parent.id())
        self
    }

    public func title(&self) -> &string { self.title.asStr() }
    public func description(&self) -> &string { self.description.asStr() }
    public func level(&self) -> MessageLevel { self.level }
    public func buttons(&self) -> MessageButtons { self.buttons }

    /// Shows the dialog and waits for a button.
    public async func show(&self) -> Result<MessageResult> {
        let choices = resultsFor(self.buttons)
        var titles: Vec<string> = Vec.withCapacity(choices.len())
        for c in choices.iter() {
            titles.push(String.from(buttonTitle(*c)))
        }
        let request = AlertRequest {
            title: self.title.clone(),
            description: self.description.clone(),
            level: match self.level {
                MessageLevel.Info => AlertLevel.Info
                MessageLevel.Warning => AlertLevel.Warning
                MessageLevel.Error => AlertLevel.Error
            },
            buttons: titles,
            parent: self.parent,
        }
        let index = platformAlert(request).await?
        if index < choices.len() {
            Ok(choices[index])
        } else {
            Ok(choices[choices.len() - 1])
        }
    }

    public func showBlocking(&self) -> Result<MessageResult> {
        task.blockOn(self.show())
    }
}

/// The buttons in on-screen order, the default first.
func resultsFor(buttons: MessageButtons) -> Vec<MessageResult> {
    var out: Vec<MessageResult> = Vec.new()
    match buttons {
        MessageButtons.Ok => out.push(MessageResult.Ok)
        MessageButtons.OkCancel => {
            out.push(MessageResult.Ok)
            out.push(MessageResult.Cancel)
        }
        MessageButtons.YesNo => {
            out.push(MessageResult.Yes)
            out.push(MessageResult.No)
        }
        MessageButtons.YesNoCancel => {
            out.push(MessageResult.Yes)
            out.push(MessageResult.No)
            out.push(MessageResult.Cancel)
        }
    }
    out
}

func buttonTitle(result: MessageResult) -> &static string {
    match result {
        MessageResult.Ok => "OK"
        MessageResult.Cancel => "Cancel"
        MessageResult.Yes => "Yes"
        MessageResult.No => "No"
    }
}
