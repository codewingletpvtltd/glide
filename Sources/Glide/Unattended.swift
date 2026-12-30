import Foundation

/// How Unrestricted goes on when nobody is at the Mac: the few questions left do not wait long, and one that nobody
/// answers skips its own step, never the task.
enum Unattended {
    static let answerWithin: TimeInterval = 120
    /// After this many unanswered questions in a row nobody is there, and asking again would only cost time.
    static let mostUnanswered = 3

    private static let goOn = "Skip only this, not by any other route either. Carry on with everything else, and at the end say what was skipped and why."
    static let skippedAtOnce = "This needs the user's yes, and the last \(mostUnanswered) questions got no answer, so it was not asked and not done. \(goOn)"

    /// What the model is told when the answer was not yes.
    static func refusal(_ answer: ConfirmAnswer) -> String {
        switch answer {
        case .noAnswer: return "Nobody answered within 2 minutes, so this was not done. \(goOn)"
        case .no: return "The user declined, so this was not done. \(goOn)"
        case .yes, .replaced: return answer.refusal
        }
    }

    static let handOff = "Nobody may be at the Mac, so this was not handed over. \(goOn)"

    /// Menu items that end the session, in the languages macOS puts in them, and buttons macOS itself shows for the same.
    private static let sessionItem = #"^(shut down|restart|log ?out( .{1,60})?|ausschalten|neustart|neu starten|.{1,60} abmelden|éteindre|redémarrer|fermer la session.{0,60}|"#
        + #"apagar( equipo)?|reiniciar|cerrar sesión.{0,60}|spegni|riavvia|esci da .{1,60}|desligar|encerrar sessão.{0,60}|выключить|перезагрузить|завершить сеанс.{0,60}|"#
        + #"关机|關機|重新启动|重新開機|退出登录.{0,60}|登出.{0,60}|システム終了|再起動|ログアウト|.{1,60}をログアウト|시스템 종료|재시동|재시작|.{0,60}로그아웃)( now)?$"#
    private static let loginWindow = "com.apple.loginwindow"
    /// Apps of macOS whose "Restart" button restarts the Mac and not the app.
    private static let systemApps: Set<String> = ["com.apple.systempreferences", "com.apple.installer"]
    private static let cancel = #"^(cancel|abbrechen|annuler|cancelar|annulla|отменить|取消|キャンセル|취소)$"#

    /// Buttons that wipe a disk or the Mac, or leave its disk readable to anyone, by the app they are in.
    private static let diskButton = #"^(erase|partition|restore|unmount and erase|delete (volume|container|partition)|löschen|partitionieren|wiederherstellen|effacer|partitionner|restaurer|"#
        + #"borrar|particionar|restaurar|inizializza|partiziona|ripristina|apagar|стереть|разбить на разделы|抹掉|分区|恢复|消去|パーティション作成|復元|지우기|파티션 나누기|복원)\b"#
    private static let eraseMac = #"erase all content|alle inhalte.{0,30}löschen|effacer (le )?contenu|borrar contenidos|inizializza contenuto|apagar (todo o )?conteúdo|стереть контент|抹掉所有内容|すべてのコンテンツと設定を消去|모든 콘텐츠 및 설정 지우기"#
    private static let turnOff = #"^(turn off|disable|deaktivieren|ausschalten|désactiver|desactivar|disattiva|desativar|выключить|关闭|關閉|オフにする|끄기)\b"#

    /// The question to ask before a click or key that nothing undoes or that ends the work, or nil.
    static func danger(_ action: Action, on target: ActionTarget?, label: String?) -> String? {
        if endsSession(action, on: target, label: label) { return "Shut down, restart or log out this Mac?" }
        let names = shown(target, label, action), app = (target?.app ?? "").lowercased()
        if app == "com.apple.diskutility", names.contains(where: { matches($0, diskButton) }) { return "Erase or change a disk in Disk Utility?" }
        guard app.contains("eraseassistant") || app == "com.apple.systempreferences" else { return nil }
        if app.contains("eraseassistant") ? !names.contains { matches($0, cancel) } : names.contains(where: { matches($0, eraseMac) }) {
            return "Erase everything on this Mac?"
        }
        // The button in System Settings says only "Turn Off…", so every one of those is asked about.
        let isSwitch = ["AXButton", "AXSwitch", "AXCheckBox"].contains(target?.role ?? "") && names.contains { matches($0, #"filevault|firewall"#) }
        return isSwitch || names.contains { matches($0, turnOff) } ? "Turn off a protection of this Mac, such as FileVault?" : nil
    }

    /// What the control a step lands on is called, without the dots after it.
    private static func shown(_ target: ActionTarget?, _ label: String?, _ action: Action) -> [String] {
        var names = (target?.names ?? []) + (label.map { [$0] } ?? [])
        if case .key(let combo, _) = action {
            guard ["return", "enter", "space"].contains(combo.lowercased()) else { return [] }
            names.append(target?.defaultButton ?? "")
        }
        return names.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "….").union(.whitespacesAndNewlines)).lowercased() }.filter { !$0.isEmpty }
    }

    /// Whether a click or key shuts down, restarts or logs out the Mac, for good or by opening the box that does.
    private static func endsSession(_ action: Action, on target: ActionTarget?, label: String?) -> Bool {
        let names = shown(target, label, action), app = target?.app ?? ""
        switch action {
        case .key(let combo, _):
            if TypedRules.logsOut(combo) { return true }
            return app == loginWindow && ["return", "enter", "space"].contains(combo.lowercased()) && !names.contains { matches($0, cancel) }
        case .click(_, _, _, _, let held):
            if app == loginWindow { return !names.contains { matches($0, cancel) } }
            guard names.contains(where: { matches($0, sessionItem) }) else { return false }
            // The Apple menu belongs to whatever app is in front. Its items have dots, which ⌥ takes away; "Restart" in an
            // app's own menu or window restarts only that app.
            let hasDots = ((target?.names ?? []) + (label.map { [$0] } ?? [])).contains { $0.hasSuffix("…") || $0.hasSuffix("...") }
            // A "Log out" link or button on a web page, also in Safari, ends only that site's session.
            if systemApps.contains(app) { return target?.role != "AXLink" }
            // A label Glide read where nothing answered may be the Apple menu of an app that hangs.
            return (target == nil || target?.role == "AXMenuItem") && (hasDots || held.contains(.maskAlternate))
        default: return false
        }
    }

    /// What the model says it wants a yes for ends the session.
    static func endsSession(_ summary: String) -> Bool {
        matches(summary, #"\b(shut\w*\s*down|power(ing)?\s*off|restart\w*|reboot\w*|log\w*\s*(me\s+|you\s+)?(out|off))\b.{0,80}\b(mac|macbook|computer|machine|laptop|session|you)\b"#)
    }

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }
}

/// How long the question being put to the user waits; nil for the ordinary time.
enum ConfirmWait {
    @TaskLocal static var seconds: TimeInterval?
}
