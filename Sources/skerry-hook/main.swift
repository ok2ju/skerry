import Darwin
import Foundation
import SkerryCore

// Skerry hook. Contract: never delay or break the agent.
// Every failure path prints nothing and exits 0, which leaves the agent's own behaviour untouched.

func bsdInfo(_ pid: pid_t) -> proc_bsdinfo? {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? info : nil
}

func executablePath(_ pid: pid_t) -> String? {
    var buffer = [CChar](repeating: 0, count: 4096)
    guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
    return buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
}

/// The agent process among this hook's ancestors, or nil when unsure.
/// The app ends a session when this process exits, so a wrong guess would drop a live session; nil only costs the crash detection.
func agentProcess(_ agent: Agent) -> proc_bsdinfo? {
    var pid = getppid()
    for _ in 0..<6 {
        guard pid > 1, let info = bsdInfo(pid), let path = executablePath(pid) else { return nil }
        if agent.isAgentExecutable(path) { return info }
        pid = pid_t(info.pbi_ppid)
    }
    return nil
}

func ttyPath(_ info: proc_bsdinfo) -> String? {
    guard info.e_tdev != 0, info.e_tdev != UInt32.max,
          let name = devname(dev_t(bitPattern: info.e_tdev), S_IFCHR) else { return nil }
    return "/dev/" + String(cString: name)
}

signal(SIGPIPE, SIG_IGN)
// The agent's name is the first argument. An unknown name forwards nothing; no argument means Claude Code, as before.
guard let agent = CommandLine.arguments.count > 1 ? Agent(rawValue: CommandLine.arguments[1]) : .claude else { exit(0) }
let input = FileHandle.standardInput.readDataToEndOfFile()
let process = agentProcess(agent)
let terminal = agent.terminal(environment: ProcessInfo.processInfo.environment, tty: process.flatMap(ttyPath))
if let output = Hook.run(input: input, agent: agent, pid: process.map { Int32($0.pbi_pid) },
                         terminal: terminal, socketPath: Paths.socketPath) {
    FileHandle.standardOutput.write(output)
}
exit(0)
