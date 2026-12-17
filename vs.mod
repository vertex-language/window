name = "window"
version = "0.1.0"
vertex = "0.2"

target {
    macos {
        deps { darwin = "*" }
    }
    windows {
        deps { windows = "*" }
    }
}
