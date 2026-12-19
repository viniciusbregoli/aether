import Foundation

private let usage = """
usage: aether                      run the window manager
       aether <command>            send a command to the running aether

commands:
  workspace <name>                 switch workspace
  move-node-to-workspace <name>    move the focused window
  move left|right|up|down          swap with the neighbour
  layout dwindle|accordion|floating
  reload-config, quit, ...         any command the config accepts
  list-workspaces [--focused|--occupied] [--json]
  list-windows [--focused|--workspace <name>] [--json]
  open-app [--workspace <name>] <app>
                                   open a new window of an app (a name like
                                   "Google Chrome", a bundle id or a .app path)
                                   on an empty hidden workspace unless
                                   --workspace is given; prints JSON
  move-node-to-workspace --window-id <id> <name>
  focus --window-id <id>           switch to the window's workspace; prints JSON
                                   with previous_workspace
  close --window-id <id>
  workspace --exact <name>         switch even with auto back-and-forth on;
                                   prints JSON with previous_workspace
  mcp                              serve the Model Context Protocol on
                                   stdin/stdout for AI agents
"""

/// Sends one command line to the running aether. Nil when it is not running or
/// the reply is malformed. The timeout covers `open-app`, which waits up to ~10s.
func requestServer(_ line: String, timeout: Int = 15) -> (code: Int32, output: String)? {
    guard let fd = connectToServer() else { return nil }
    defer { close(fd) }
    setTimeout(fd, seconds: timeout)
    send(fd, line + "\n")
    let reply = String(decoding: receive(fd), as: UTF8.self)
    guard let newline = reply.firstIndex(of: "\n"), let code = Int32(reply[..<newline]) else { return nil }
    return (code, String(reply[reply.index(after: newline)...]))
}

/// Sends `words` to the running aether, prints its reply and exits with its status.
func runClient(_ words: [String]) -> Never {
    if words.first == "--help" || words.first == "-h" {
        print(usage)
        exit(0)
    }
    guard let reply = requestServer(words.joined(separator: " ")) else {
        // Told apart only on failure, so a normal call connects once.
        if let fd = connectToServer() {
            close(fd)
            FileHandle.standardError.write(Data("aether: no reply from the running instance\n".utf8))
        } else {
            FileHandle.standardError.write(Data("aether: not running (nothing is listening on \(socketPath))\n".utf8))
        }
        exit(1)
    }
    (reply.code == 0 ? FileHandle.standardOutput : FileHandle.standardError).write(Data(reply.output.utf8))
    exit(reply.code)
}
