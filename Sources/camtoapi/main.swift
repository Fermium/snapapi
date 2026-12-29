import CamCore
import Foundation

let socket = ControlSocket.url(support: CamApp.paths.support)
let output = CommandLineTool.run(Array(CommandLine.arguments.dropFirst())) { try ControlSocket.call($0, at: socket) }
if !output.out.isEmpty { print(output.out) }
if !output.err.isEmpty { FileHandle.standardError.write(Data((output.err + "\n").utf8)) }
exit(output.code)
