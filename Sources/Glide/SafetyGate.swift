import AppKit
import ApplicationServices
import Carbon.HIToolbox

enum Risk: String, Codable {
    case send = "send this"
    case post = "post this"
    case pay = "pay or place this order"
    case delete = "delete this"

    /// The question's first words, such as "Send this".
    var asked: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }

    /// Words in the model's confirm summary that name this kind of step.
    var words: Set<String> {
        switch self {
        case .send: ["send", "sends", "sending", "sent", "enviar", "envoyer", "senden", "inviare", "bhejo", "भेजें", "发送", "發送", "送信", "보내기", "إرسال", "отправить",
                     "verzenden", "versturen", "wyślij", "wysłać", "gönder", "kirim", "gửi", "skicka"]
        case .post: ["post", "posts", "posting", "posted", "publish", "tweet", "publicar", "publier", "veröffentlichen", "pubblicare", "发布", "發佈", "投稿", "게시", "نشر", "опубликовать",
                     "publiceren", "opublikuj", "opublikować", "yayınla", "publikasikan", "đăng", "publicera"]
        case .pay: ["pay", "order", "buy", "purchase"]
        case .delete: ["delete", "deleting", "deleted", "erase", "remove", "trash", "empty", "discard", "uninstall",
                       "eliminar", "borrar", "supprimer", "löschen", "excluir", "apagar", "eliminare", "hatao", "हटाएं", "删除", "刪除", "削除", "삭제", "حذف", "удалить"]
        }
    }
}

/// Where a control is, for the ring drawn while the user is asked about it. All are equal on purpose: a control that
/// moved a little while the user was reading is still the one they said yes to.
struct ControlFrame: Equatable {
    var rect: CGRect?
    static func == (a: ControlFrame, b: ControlFrame) -> Bool { true }
}

/// What an action is about to land on: the control under a click, or the focused one for a key.
struct ActionTarget: Equatable {
    var app = ""
    var role = ""
    var subrole = ""
    var names: [String] = []
    /// For a drag: the window under the drop point (its CGWindowList number), and where the drag starts.
    var window: Int?
    var dragStart: DragStart?
    /// For Return: the button the focused window presses for it, whatever has the focus.
    var defaultButton = ""
    /// What the dialog around the button says, read only for a button such as OK whose own name says nothing.
    var dialog = ""
    /// A browser's own text field, not one of the page: the address bar in any language. Read only when an address is typed.
    var outsidePage = false
    /// A menu item whose shortcut is ⌘V, whatever its name is in the user's language.
    var pastes = false
    /// Global screen points, read only when the step is risky.
    var frame = ControlFrame()
    /// True when the topmost non-pass-through window at a click or drag point belongs to Glide itself.
    var isGlide = false
    /// The web site of the page a button that pays is on; empty outside a browser and when it cannot be read.
    var site = ""

    var isPassword: Bool { role == "AXSecureTextField" || subrole == "AXSecureTextField" }
}

struct DragStart: Equatable {
    var app = ""
    /// The element under the start point.
    var role = ""
    var window: Int?
    /// The start window's bounds and the start point, in global screen points.
    var frame = CGRect.null
    var point = CGPoint.zero
    var isGlide = false
}

enum RiskRules {
    private static let buttons: Set<String> = ["AXButton", "AXLink", "AXMenuItem", "AXMenuButton"]
    private static let chatApps: Set<String> = [
        "com.apple.MobileSMS", "net.whatsapp.WhatsApp", "com.tinyspeck.slackmacgap", "ru.keepcoder.Telegram",
        "com.hnc.Discord", "com.microsoft.teams2", "com.microsoft.teams", "org.whispersystems.signal-desktop",
        "com.tencent.xinWeChat", "jp.naver.line.mac", "com.facebook.archon", "us.zoom.xos", "im.riot.app",
        "com.viber.osx", "com.skype.skype",
    ]
    private static let terminals: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.Warp-Stable",
        "net.kovidgoyal.kitty", "com.github.wez.wezterm", "com.anthropic.claudefordesktop",
    ]

    private static let price = #"([$€£₹¥₩]|\b(usd|eur|gbp|inr|rs\.?))\s?\d|(?<![\d.,])\d[\d.,]*+\s?([$€£₹¥₩]|(usd|eur|gbp|inr|dollars?|euros?|pounds|rupees|btc|eth|usdc|usdt)\b)"#

    static func namesPrice(_ text: String) -> Bool { matches(text, price) }

    /// "Send $50" pays and sends, so a no to sending holds it back too.
    static func sendsMoney(_ target: ActionTarget?) -> Bool { target?.names.contains { matches(clean($0), #"^(send|transfer)\b"#) } == true }

    static let labels = patterns(few: ".*", more: ".*", orButton: (pay: "|donate( now)?|withdraw( funds| money)?|start (my |your )?free trial", delete: #"|uninstall\b.{0,30}"#))
    /// A long link is more likely a headline ("Pay attention to these five signs") than something it does, and
    /// a "Donate" link only opens a page.
    static let linkLabels = patterns(few: ".{0,25}", more: ".{0,40}", orButton: (pay: "", delete: "|uninstall"))

    private static func patterns(few: String, more: String, orButton: (pay: String, delete: String)) -> [(Risk, String)] {
        [
            // Before `.send`, whose words the first of these start with. "Subscribe" alone follows a channel.
            (.pay, #"^((send|transfer)( (the|your|my|all))? (money|payments?|funds|amount)\b(?! (reminder|request|link|receipt|details))\#(few)|"#
                + #"(place (the |your |my )?)?order (and|&) pay( now)?|pay (and|&) (place )?order)$|^(send|transfer|subscribe)\b.{0,40}?(\#(price))"#),
            // A price or count may follow the phrase after a separator ("Place order · $12.99"); a plain word may not ("Purchase history").
            (.pay, #"^(pay\b\#(few)|(place (your )?(order|bid)|buy now|order now|complete (purchase|order|payment)|(confirm|accept|agree|continue) (and|&) (pay|buy|order)|confirm (payment|order|purchase)|submit (order|payment)|purchase|transfer (money|funds)|sign and pay\#(orButton.pay))(\s*[·•|:(\[$€£₹¥–—-]\#(more))?)$"#),
            // "Send to Back" and "Send Backward" order shapes in a drawing.
            (.send, #"^(send\b(?! (to back|to the back|backwards?)$)\#(few)|schedule send)$"#),
            (.post, #"^(post|publish|tweet|repost)( now| all| reply| comment)?$"#),
            (.delete, #"^((delete|erase)\b\#(more)|empty (the )?(trash|bin)|.{0,30}permanently.{0,30}|move to (the )?(trash|bin)|don't save|"#
                + #"discard( changes| draft)?|cancel (my |your )?(subscription|membership|order)\#(orButton.delete))$"#),
        ] + foreign + foreignMore
    }

    /// Whole labels only: these languages have no word breaks to rely on, or use the same word inside ordinary ones.
    /// Words that also mean "clear", "submit an order form" or "remove from a list" are left out where a clearer one exists.
    /// A price or count ("Pagar 20 €") and a shortcut hint ("Enviar (⌘Enter)") may follow.
    private static let foreign: [(Risk, String)] = [
        (.pay, "pagar( ahora| agora)?|comprar (ahora|agora)|realizar pedido|fazer pedido|confirmar (el )?(pago|pagamento|pedido)|"
            + "payer( maintenant)?|acheter maintenant|passer (la )?commande|(valider|confirmer) (le )?paiement|"
            + "bezahlen|jetzt (be)?zahlen|jetzt (kaufen|bestellen)|(kosten|zahlungs)pflichtig bestellen|zahlung bestätigen|"
            + "paga( ora| adesso)?|acquista ora|effettua (l')?ordine|conferma (il )?(pagamento|ordine)|"
            + "(अभी )?भुगतान करें|अभी खरीदें|ऑर्डर दें|bhugtan kar(ein|en|o)|"
            + "(立即|确认|確認)?(支付|付款)|立即(购买|購買)|提交(订单|訂單)|支払う|今すぐ(支払う|購入|買う)|支払いを確定(する)?|購入する|注文を確定(する)?|"
            + "결제(하기)?|지금 (결제|구매)|구매하기|주문하기|ادفع( الآن)?|دفع|اشتر الآن|تأكيد (الدفع|الطلب)|"
            + "оплатить( сейчас)?|купить сейчас|подтвердить (оплату|заказ)|"
            // "Confirm & pay", "Pay with card" and moving money.
            + "(confirmar|aceptar|aceitar|continuar) (y|e|&) (pagar|comprar)|(confirmer|valider|accepter|continuer|commander) (et|&) (payer|acheter|commander)|"
            + "(bestätigen|weiter|bestellen) (und|&) (be)?zahlen|(conferma|accetta|continua|ordina) (e|&) (paga|acquista)|"
            + "(pagar|paga) con .{1,25}|pagar com .{1,25}|payer (avec|par) .{1,25}|mit .{1,25} (be)?zahlen|"
            + "transferir (dinero|dinheiro)|(effectuer|valider) le virement|geld überweisen|überweisung (ausführen|bestätigen)|invia (denaro|bonifico)|"
            + "подтвердить и оплатить|оплатить (картой|через) .{0,25}|перевести деньги|"
            + "(确认|確認)(并|並)(支付|付款)|(确认|確認|立即)?(转账|轉帳)|(確認|確定)して(支払う|購入(する)?)|振り込む|동의하고 결제(하기)?|송금(하기)?|"
            + "تأكيد ودفع|تحويل الأموال|पुष्टि करें और भुगतान करें|पैसे भेजें"),
        (.send, "enviar( ahora| agora| mensaje| mensagem| correo| e-?mail)?|envoyer( maintenant| le message)?|((jetzt|nachricht) )?senden|"
            + "invia( ora| messaggio)?|(संदेश )?भेज(ें|ो)|bhej(o|ein|en)|(发送|發送|傳送)(消息|訊息)?|(今すぐ)?送信(する)?|((메시지|지금) )?보내기|전송|"
            + "أرسل|إرسال( الآن)?|отправить( сейчас| сообщение)?"),
        (.post, "publicar( ahora| agora)?|tuitear|tweetar|postar|publier( maintenant)?|tweeter|posten|(beitrag )?veröffentlichen|twittern|"
            + "pubblica( ora)?|twitta|(पोस्ट|प्रकाशित|ट्वीट) करें|发布|發佈|發布|发表|發表|发帖|投稿(する)?|(ポスト|ツイート|公開)する|"
            + "게시(하기)?|트윗하기|نشر|انشر|опубликовать( сейчас)?|твитнуть"),
        (.delete, "(eliminar|borrar)( definitivamente| para siempre| todo| mensaje| correo)|eliminar|(vaciar|mover a) (la )?papelera|no guardar|"
            + "supprimer( définitivement)?|vider la corbeille|(placer|mettre|déplacer) (dans|vers) la corbeille|ne pas enregistrer|"
            + "(endgültig )?löschen|papierkorb (ent)?leeren|in den papierkorb( legen| verschieben)?|nicht (sichern|speichern)|"
            + "(excluir|apagar)( permanentemente| para sempre| tudo)?|esvaziar (a )?lixeira|mover para (a lixeira|lixeira|o lixo)|não (salvar|guardar)|"
            + "elimina( definitivamente)?|svuota (il )?cestino|sposta nel cestino|non salvare|"
            + "हटाएं|हटाएँ|मिटाएं|मिटाएँ|डिलीट करें|hatao|hata do|"
            + "(永久|彻底|徹底)?(删除|刪除)|清空(废纸篓|回收站|垃圾桶)|移[到至](废纸篓|回收站|垃圾桶)|不(存储|保存|儲存)|"
            + "(完全に)?削除(する)?|ゴミ箱(を空にする|に入れる|に移動)|保存しない|(영구 )?삭제(하기)?|휴지통 비우기|휴지통으로 이동|저장 안 함|"
            + "حذف( نهائي[ًا]{0,2})?|إفراغ سلة المهملات|نقل إلى سلة المهملات|عدم الحفظ|"
            + "удалить( навсегда| всё| все)?|очистить корзину|переместить в корзину|не сохранять"),
    ].map { ($0, wholeLabel($1)) }

    private static func wholeLabel(_ words: String) -> String { #"^(\#(words))(\P{L}{0,3}R?\P{L}{0,3}\d\P{L}{0,20})?( ?\(.{1,20}\))?$"# }

    /// Dutch, Polish, Turkish, Indonesian, Vietnamese and Swedish, one line each.
    private static let foreignMore: [(Risk, String)] = [
        (.pay, wholeLabel("""
            (nu )?betalen|nu (kopen|bestellen)|bestelling plaatsen|\
            zapłać( teraz)?|kup teraz|złóż zamówienie|(zamawiam|kupuję) i płacę|\
            (şimdi )?öde|ödeme yap|(şimdi )?satın al|siparişi (ver|onayla)|ödemeyi onayla|\
            bayar( sekarang)?|beli sekarang|buat pesanan|\
            thanh toán ngay|mua ngay|đặt hàng|xác nhận thanh toán|\
            betala( nu)?|köp nu|slutför köp|\
            (bevestigen|bestellen) (en|&) betalen|betalen met .{1,25}|geld overmaken|\
            (potwierdź|potwierdzam) i (zapłać|płacę)|zapłać (kartą|przez) ?.{0,25}|wyślij przelew|\
            onayla ve öde|para gönder|konfirmasi (dan|&) bayar|bayar dengan .{1,25}|transfer uang|\
            xác nhận và thanh toán|chuyển tiền|(bekräfta|godkänn) (och|&) betala|betala med .{1,25}|skicka pengar
            """)),
        (.send, wholeLabel("""
            verzend(en)?|versturen|verstuur|\
            wyślij( teraz| wiadomość)?|\
            ((şimdi|mesaj|mesajı) )?gönder|\
            kirim( sekarang| pesan)?|\
            gửi( ngay| tin nhắn)?|\
            skicka( nu| meddelande)?
            """)),
        (.post, wholeLabel("""
            publiceren|bericht plaatsen|\
            opublikuj|\
            yayınla|\
            publikasikan|terbitkan|\
            đăng( bài)?|\
            publicera
            """)),
        (.delete, wholeLabel("""
            (definitief )?verwijder(en)?|prullenmand legen|(verplaats )?naar prullenmand|niet (bewaren|opslaan)|\
            usuń( trwale| na zawsze)?|opróżnij kosz|przenieś do kosza|nie (zachowuj|zapisuj)|\
            (kalıcı olarak )?sil|çöp sepetini boşalt|çöp sepetine taşı|kaydetme|\
            hapus( permanen| selamanya)?|kosongkan tong sampah|pindahkan ke tong sampah|jangan simpan|\
            (xóa|xoá)( vĩnh viễn)?|dọn sạch thùng rác|chuyển vào thùng rác|không lưu|\
            radera( permanent)?|töm papperskorgen|flytta till papperskorgen|spara inte
            """)),
    ]

    /// Buttons that say yes to whatever the dialog around them asks.
    static func isAnswer(_ label: String) -> Bool {
        matches(clean(label), "^(ok|okay|yes(,.{1,30})?|continue|confirm|proceed|remove|got it)$") || matches(clean(label), foreignAnswer)
    }

    private static let foreignAnswer = """
        ^(sí|aceptar|continuar|confirmar|quitar|oui|accepter|continuer|confirmer|retirer|\
        ja|weiter|fortfahren|bestätigen|entfernen|sì|si|accetta|continua|conferma|rimuovi|sim|aceitar|prosseguir|remover|\
        हाँ|हां|जारी रखें|पुष्टि करें|ठीक( है)?|是的?|好的?|确[定认]|確[定認]|继续|繼續|移除|はい|続ける|続行|了解|예|네|확인|계속|제거|\
        نعم|موافق|متابعة|استمرار|تأكيد|حسن[ًا]{1,2}|إزالة|да|ок|хорошо|продолжить|подтвердить|убрать|\
        doorgaan|akkoord|bevestig(en)?|tak|kontynuuj|potwierdź|dalej|evet|tamam|devam( et)?|onayla|kaldır|\
        ya|oke|lanjutkan|konfirmasi|có|đồng ý|tiếp tục|xác nhận|fortsätt|bekräfta)([,،、，].{1,30})?$
        """

    /// Asked only about `isAnswer` buttons. A settings sheet can mention deleting in passing, so a word alone is not enough.
    private static let dialogs: [(Risk, String)] = [
        (.delete, #"^(delete|erase|discard)\b|\b(delete|erase|discard)\b[^?]{0,120}\?|\bpermanently\b|\b(can't|cannot|can not) be undone\b|\bcan't undo\b|\bwill be (deleted|erased)\b"#),
        (.pay, #"\b(pay|purchase|buy)\b[^?]{0,120}\?|\bplace (the|your|this|my) order\b|\byou('ll| will) be charged\b|\bconfirm (your |the )?(payment|purchase)\b"#),
        (.send, #"\bsend\b[^?]{0,120}\?"#),
        (.post, #"\b(publish|tweet)\b[^?]{0,120}\?"#),
    ] + foreignDialogs

    /// The verb and the question that follows it. Chinese, Japanese and Korean have no word breaks, and may end a question without a mark.
    private static func question(_ words: String, joined: String) -> String {
        #"(\b(\#(words))\b|\#(joined))[^?？؟]{0,120}([?？؟]|吗|嗎|すか|습니까|까요)"#
    }

    /// The same questions in the languages of `foreign`.
    private static let foreignDialogs: [(Risk, String)] = [
        (.delete, question("""
            eliminar|borrar|descartar|supprimer|effacer|löschen|verwerfen|eliminare|cancellare|excluir|apagar|удалить|стереть|\
            verwijderen|usunąć|sil(mek|insin)|hapus|menghapus|xóa|xoá|radera
            """, joined: "删除|刪除|抹掉|清空|削除|消去|삭제|지우|حذف|हटा|मिटा|डिलीट")),
        (.delete, """
            no se puede deshacer|permanentemente|irréversible|définitivement|ne (peut|pourra) pas être annulée?|\
            endgültig|unwiderruflich|nicht (rückgängig gemacht|widerrufen) werden|definitivamente|non può essere annullat|irreversibil|\
            não (pode|poderá) ser desfeit|безвозвратно|(нельзя|невозможно) отменить|необратим|\
            永久(删除|刪除)|无法(撤销|恢复|还原)|無法(復原|還原)|不[可能](撤销|恢复)|元に戻(せません|すことはできません)|取り消せません|完全に削除|\
            되돌릴 수 없|취소할 수 없|영구적으로|لا يمكن التراجع|بشكل دائم|نهائي[ًا]{1,2}|पूर्ववत नहीं|स्थायी रूप से|\
            ongedaan (worden )?(gemaakt|maken)|nie można cofnąć|nieodwracaln|geri alınamaz|kalıcı olarak|(dapat|bisa) diurungkan|secara permanen|\
            không thể hoàn tác|vĩnh viễn|(kan|går) inte (att )?ångra
            """),
        (.delete, #"""
            \b(se eliminarán?|serán? eliminad|(sera|seront) supprimé|(verrà|verranno) eliminat|(será|serão) excluíd|будет удал[её]н|будут удалены)|\#
            \b(wird|werden)\b.{0,80}\bgelöscht|将被删除|將被刪除|削除されます|삭제됩니다|سيتم حذف|हटा दिया जाएगा|\#
            (wordt|worden) verwijderd|zostan(ie|ą) usunięt|silinecek|akan dihapus|sẽ bị (xóa|xoá)|kommer att raderas
            """#),
        (.pay, question("""
            pagar|comprar|payer|acheter|bezahlen|kaufen|pagare|acquistare|оплатить|купить|betalen|kopen|zapłacić|kupić|\
            öde(mek|nsin)|satın al(mak|ınsın)|bayar|membayar|membeli|thanh toán|mua|betala|köpa
            """, joined: "支付|付款|购买|購買|購入|支払|결제|구매|الدفع|شراء|भुगतान|खरीद")),
        (.pay, """
            se (te|le) cobrará|vous serez (débité|facturé)|abgebucht|in rechnung gestellt|(verrà|verranno) addebitat|será cobrad|\
            (будет|будут) списан|将(向[您你])?收取|請求されます|청구됩니다
            """),
        (.send, question("enviar|envoyer|senden|schicken|inviare|отправить|verzenden|versturen|wysłać|gönder(mek|ilsin)|kirim|mengirim|gửi|skicka",
                         joined: "发送|發送|傳送|送信|보내|전송|إرسال|भेज")),
        (.post, question("publicar|publier|veröffentlichen|posten|pubblicare|опубликовать|publiceren|opublikować|yayınla(mak|nsın)|publikasikan|đăng bài|publicera",
                         joined: "发布|發佈|發布|发表|發表|投稿|公開|게시|نشر|प्रकाशित")),
    ]

    private static func risk(ofButton label: String, link: Bool = false, in dialog: String) -> Risk? {
        if let risk = risk(ofLabel: label, link: link) { return risk }
        guard !dialog.isEmpty, isAnswer(label) else { return nil }
        let text = clean(dialog)
        return dialogs.first { matches(text, $0.1) }?.0
    }

    /// The names browsers give the address bar in English. In other languages it is known by its place, `outsidePage`.
    private static let addressBar = #"address and search bar|smart search field|enter address|^(address|url|location)( bar)?$"#

    static func isAddressBar(_ target: ActionTarget?) -> Bool {
        guard let target, TabbedApps.hasTabs(target.app) else { return false }
        return target.outsidePage || target.names.contains { matches($0, addressBar) }
    }

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        // As NSString: a match that ends inside a Hindi syllable ("भेज" in "भेजो") is no Swift range, and would count as none.
        (text as NSString).range(of: pattern, options: [.regularExpression, .caseInsensitive]).location != NSNotFound
    }

    /// Web apps wrap shortcut hints in invisible direction marks and join words with no-break spaces.
    private static func clean(_ label: String) -> String {
        var scalars = String.UnicodeScalarView()
        for s in label.precomposedStringWithCanonicalMapping.unicodeScalars where s.properties.generalCategory != .format {
            scalars.append(s.properties.isWhitespace ? " " : s)
        }
        return straightApostrophes(String(scalars)).replacingOccurrences(of: " {2,}", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    private static func risk(ofLabel name: String, link: Bool = false) -> Risk? {
        let label = clean(name)
        return (link ? linkLabels : labels).first { matches(label, $0.1) }?.0
    }

    /// The window's default button as the target, when that is what makes Return risky.
    static func defaultButton(of target: ActionTarget?, causing risk: Risk) -> ActionTarget? {
        guard let target, !buttons.contains(target.role), self.risk(ofButton: target.defaultButton, in: target.dialog) == risk else { return nil }
        return ActionTarget(app: target.app, role: "AXButton", names: [target.defaultButton], dialog: target.dialog, frame: target.frame)
    }

    /// Whether the dialog's words, not the button's own, are what makes pressing it risky.
    static func dependsOnDialog(_ target: ActionTarget?) -> Bool {
        guard let target, !target.dialog.isEmpty else { return false }
        return !target.names.contains { risk(ofLabel: $0) != nil }
    }

    static func risk(of action: Action, on target: ActionTarget?) -> Risk? {
        switch action {
        case .click:
            return target.flatMap(pressing)
        case .key(let combo, _):
            guard let (code, flags) = try? Keys.parse(combo) else { return nil }
            return risk(ofKey: code, flags, on: target)
        case .type(let text):
            // Typed spaces and line breaks are real key presses, and a button that has the focus takes them.
            return text.contains(where: \.isWhitespace) ? target.flatMap(pressing) : nil
        default:
            return nil
        }
    }

    private static func pressing(_ target: ActionTarget) -> Risk? {
        guard buttons.contains(target.role) else { return nil }
        return target.names.lazy.compactMap { risk(ofButton: $0, link: target.role == "AXLink", in: target.dialog) }.first
    }

    private static let textEntry: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]

    private static func risk(ofKey code: CGKeyCode, _ flags: CGEventFlags, on target: ActionTarget?) -> Risk? {
        let command = flags.contains(.maskCommand)
        if code == 51 || code == 117 {
            guard command else { return nil }
            if !flags.isDisjoint(with: [.maskAlternate, .maskShift]) { return .delete }
            // In Finder it moves the selected files to the Trash; while a name is edited it only deletes text.
            guard code == 51, let target, target.app == "com.apple.finder" else { return nil }
            return textEntry.contains(target.role) ? nil : .delete
        }
        if let target, buttons.contains(target.role), code == 36 || code == 49 {
            return pressing(target)
        }
        if let target, isClaudeCode(target) { return nil }
        // Mail's ⌘⇧D, by character: the key that types D differs between layouts. Named keys above are physical.
        if command, flags.contains(.maskShift), target?.app == "com.apple.mail", code == (try? Keys.parse("cmd+d"))?.0 { return .send }
        guard code == 36 else { return nil }
        if command { return .send }
        guard !flags.contains(.maskShift), !flags.contains(.maskAlternate), let target else { return nil }
        // In a text area Return starts a new line instead of pressing the default button.
        if target.role != "AXTextArea", let risk = risk(ofButton: target.defaultButton, in: target.dialog) { return risk }
        if target.names.contains(where: { matches($0, #"\b(card number|cvc|cvv|expiry|expiration date|security code)\b"#) || matches(clean($0), foreignCard) }) { return .pay }
        if target.subrole == "AXSearchField" || target.names.contains(where: { isSearchName($0) || matches(clean($0), foreignSearch) }) { return nil }
        if chatApps.contains(target.app) { return .send }
        return target.names.contains { matches($0, #"\b(message|reply|comment|chat)\b"#) || matches(clean($0), foreignMessage) } ? .send : nil
    }

    // Field names in the languages of `foreign`. Words that also name an ordinary field (a due date, a sign-in code, news) are left out.
    private static let foreignCard = #"\b(número d[eo] (la )?(tarjeta|cartão)|numéro de (la )?carte|cryptogramme|kartennummer|kartenprüfnummer|prüfziffer|numero (della )?carta|"#
        + #"номер карты|срок действия карты|kaartnummer|numer karty|kart numarası|nomor kartu|số thẻ|kortnummer)\b|信用卡|银行卡号|卡[号號]|カード番号|카드 ?번호|رقم البطاقة|कार्ड (नंबर|संख्या)"#
    private static let foreignMessage = #"\b(mensaje|responder|comentarios?|comentar|répondre|commentaire|commenter|nachricht|antworten|kommentar|kommentieren|messaggio|rispondi|commento|commenta|"#
        + #"mensagem|comentários?|сообщени[ея]|ответить|комментари[йия]|комментировать|(een|je|uw|nieuw) bericht|beantwoorden|reageren|opmerking|wiadomość|odpowiedz|komentarz|"#
        + #"mesaj|mesajı|yanıtla|yorum|pesan|balas|komentar|tin nhắn|nhắn tin|bình luận|meddelande|svara|رد|الرد)\b|消息|訊息|回复|回覆|评论|評論|留言|メッセージ|返信|コメント|메시지|답장|댓글|رسالة|تعليق|संदेश|मैसेज|टिप्पणी"#
    /// Only where the name starts or ends as a search does, so a message box for a channel called "#suche" still asks.
    private static let foreignSearch = #"^(buscar|busca|búsqueda|rechercher?|suchen?|cerca(re)?|pesquisar?|procurar|поиск|искать|найти|zoek(en)?|szukaj|wyszukaj|ara|arama|cari|tìm( kiếm)?|sök)\b|"#
        + #"^(搜索|搜尋|搜寻|查找|検索|검색|بحث|البحث|खोजें)|(^| )(durchsuchen|suchen|검색|खोजें)$|を検索$"#

    /// "search" inside a name is not enough: "Message #job-search" and "#research" are message boxes.
    private static func isSearchName(_ name: String) -> Bool {
        // Every repeat is bounded: the name comes from the app or web page.
        matches(name, #"^search\b|\bsearch\W{0,5}(\([^)]{0,20}\)\W{0,5})?$|\bsearch (field|bar|box)\b"#)
            && !matches(name, #"#|\b(message(?! search)|reply|comment|chat(?! search))\b"#)
    }

    private static func isClaudeCode(_ target: ActionTarget) -> Bool {
        if terminals.contains(target.app) { return true }
        // A web page names its own fields, so the label only counts outside a browser.
        return !TabbedApps.hasTabs(target.app) && target.names.contains { matches($0, "claude code") }
    }

    /// Keyboards and dictation type "don’t" with a curly or modifier apostrophe.
    private static func plain(_ request: String) -> String {
        straightApostrophes(spokenText(request, limit: .max))
    }

    private static func straightApostrophes(_ text: String) -> String {
        text.replacingOccurrences(of: "[\u{2018}\u{2019}\u{02BC}\u{02B9}\u{2032}\u{00B4}\u{FF07}`]", with: "'", options: .regularExpression)
    }

    // Requests in the other languages whose buttons are known above. Only orders count as permission ("envía", not
    // "para enviar"), and any no, "before" or draft in the same request takes it back.
    private static let foreignSend = #"\b(env[ií]a(lo|la|le|les|los|las)?|envoie[sz]?|envoyez|sende|schicke?|invia(lo|la|gli|le)?|отправь(те)?)\b|发送|发给|發送|傳給|送って|送信して|보내\s?(줘|주세요)|전송해|أرسل|भेज(ो|ें| दो| दें)|"#
        + #"\b(verstuur|stuur|verzend|wyślij|gönder)\b|(?<!\b(att|để|untuk)\s)\b(kirim(kan)?|gửi|skicka)\b"#
    private static let foreignPost = #"\b(publ[ií]ca(lo|la)?|publique|publie[sz]?|veröffentliche|pubblica(lo|la)?|опубликуй(те)?)\b|发布|發佈|投稿して|게시해|انشر|पोस्ट कर|"#
        + #"\b(publiceer|opublikuj|yayınla|publikasikan|terbitkan)\b|(?<!\b(att|để)\s)\b(đăng bài|publicera)\b"#
    private static let foreignDelete = #"\b(b[oó]rra(lo|la|los|las)?|elim[ií]na(lo|la|los|las|li|le)?|supprime[sz]?|lösche|apag(a|ue)|exclu[ai]|удали(те)?|hatao|hata do)\b|删除|刪除|削除して|삭제해|지워|احذف|हटाओ|हटा दो|डिलीट कर|"#
        + #"\b(verwijder|usuń)\b|\bsil[.!\s]*$|(?<!\b(att|để|untuk)\s)\b(hapus(kan)?|xóa|xoá|radera)\b"#
    private static let foreignSending = #"\b(env[ií](ar|es|en|e|a|o)(lo|la|le|les|los|las)?|mand(ar|es|e|a)(lo|la|le|les)?|envo(yer|yez|ie|ies)|(ab|ge)?send(e|en|est|et)|(ge)?schick(e|en|t|st)?|invi(a|are|arlo|arla)|"#
        + #"publi(car|que|ques|er|ez|e|es)|post(ar|en)|pubblic(a|are|arlo)|veröffentlich\w{0,3})\b|отправ|посыла|публику|[发發送寄]|投稿|보내|전송|게시|رسل|إرسال|نشر|भेज|पोस्ट|"#
        + #"\b(verstu(ur|ren|urd)|stu(ur|ren)|verzend(en)?|publice(er|ren)|wyśl\w*|wysyła\w*|o?publikuj\w*|gönder\w*|yayınla\w*|(me?ng|di)?kirim(kan)?|publikasikan|terbitkan|gửi|đăng bài|skicka\w?|publicera)\b"#
    private static let foreignNo = #"\b(no|n[ãa]o|non|ne|pas|sans|sin|sem|senza|nicht|ohne|mat|nahi|не|без|لا|دون|بدون|borrador|rascunho|brouillon|entwurf|bozza|черновик\w{0,3}|antes|avant|bevor|prima|перед|قبل|مسودة)\b|\bn'|"#
        + "[不别別勿]|ない|せず|않|지\\s?마|말고|मत|नहीं|बिना|पहले|草稿|之前|前に|下書き|초안|전에|"
        + #"\b(niet|geen|zonder|nooit|eerst|voordat|nie|bez|najpierw|gönderme(den|yin)?|sakın|önce|taslak|jangan|tanpa|tidak|không|đừng|chưa|inte|utan|innan|utkast)\b"#

    /// The other ways of saying no, which only count right before the verb.
    private static let refusing = #"\b(not|cannot|can'?t|won'?t|(should|must|could|would|is|are|does|did|need|may|might)n'?t)\s+(\w+\s+){0,2}"#

    /// "mat" is Hindi for "don't" only beside a verb; otherwise it can be a name.
    private static let holdsBackSending = refusing + #"(send(ing)?|sent|post(ed|ing)?|publish(ed|ing)?|tweet(ed|ing)?)\b|"#
        + #"\b(don'?t|do\s+not|never|before (it goes|sending|posting|you)|nahi|without\s+(\w+\s+){0,3}(send|sending|post|posting|publishing|tweeting|"#
        + #"asking|checking|confirming|telling|showing|ok|okay|approval|permission)|(send|post|publish|tweet)\s+nothing)\b|"#
        + #"\bmat\s+(bhej\w*|kar\w*|do|dena|post|send)\b|\bbhej\w*\s+mat\b(?!\s+ko\b)"#

    /// A draft that is itself the thing to send: "send Raj the final draft", "send the one in my drafts". Not "I can send
    /// the draft later", nor "send me the draft".
    private static let sendsADraft =
        #"(?<!\b(i|we|can|could|may|might|will|ll|would|should|later)\s)\b(send|post|publish|tweet)\s+((?!(me|us)\b)\w+\s+)?"#
        + #"((the|my|this|that|these|those)\s+((?!(as|in|a|an|no|or|and|only|just)\b)\w+\s+)?drafts?\b|"#
        + #"(it|(the|this|that)\s+\w+)\s+(in|from)\s+(the|my)\s+drafts\b)"#

    /// The request says not to delete ("don't delete anything"). A no about something before it counts too: Glide then asks.
    private static func forbidsDeleting(_ request: String) -> Bool {
        let text = plain(request)
        if matches(text, #"\bbefore you\b|\b(delete|erase)\s+(mat|nahi)\b"#)
            || matches(text, refusing + #"(delet(e|ed|ing)|eras(e|ed|ing)|emptied|remov(e|ed|ing)|trash(ed|ing)?)\b"#)
            || matches(text, refusing + #"(empty (the )?(trash|bin)|mov(e|ing)\b.{0,60}?\bto (the )?(trash|bin))\b"#) { return true }
        guard let no = text.range(of: #"\b(don'?t|do\s+not|never|without|before|mat|nahi)\b"#, options: [.regularExpression, .caseInsensitive]) else { return false }
        return matches(String(text[no.upperBound...]),
                       #"\b(delet(e|ing)|eras(e|ing)|empty(ing)?|remov(e|ing)|trash(ing)?|asking|checking|confirming|telling|showing|ok|okay|approval|permission)\b"#)
    }

    /// The request says in so many words not to delete. `forbidsDeleting` also counts "without asking", which here would
    /// turn a request that wants no questions into one that asks about every file.
    static func forbidsAnyDelete(_ request: String) -> Bool {
        let text = plain(request)
        let verb = #"\b(delet(e|ed|es|ing)|eras(e|ed|ing)|remov(e|ed|ing)|trash(ed|ing)?|empty(ing)? (the )?(trash|bin)|mov(e|ing)\b[^.,;!?\n]{0,60}?\bto (the )?(trash|bin))\b"#
        // "Files that aren't needed" says which ones, and "don't ask before deleting" wants them gone.
        let no = #"\b(don'?t|do\s+not|never|without|(mustn|shouldn|can|won)'?t|must\s+not|should\s+not|not\s+to|cannot)\b(?!\s+(forget|hesitate|fail|worry|wait|mind|stop|ask|check|confirm|tell|bother|warn)(ing)?\b)"#
        // "Files that don't open and remove duplicates" gives two orders; "don't go and delete" gives one.
        let another = #"\b(just|but|until|so|then|before)\b|(?<!\b(go|move|rename|touch|change) )\band (also )?"# + verb
        var from = text.startIndex
        while let ban = text.range(of: no + "((?!" + another + #")[^.,;!?\n]){0,60}?"# + verb, options: [.regularExpression, .caseInsensitive], range: from..<text.endIndex) {
            if !sparesOnlySome(String(text[..<ban.lowerBound]), String(text[ban]), String(text[ban.upperBound...].prefix(120))) { return true }
            from = ban.upperBound
        }
        return matches(text, #"\b(delet|eras|remov)e\s+(nothing|mat|nahi)\b|\b(mat|nahi)\s+(delet|eras|remov)e\b"#)
            || matches(text, foreignDeleting) && (matches(text, foreignNo) || matches(text, #"\b(nada|nichts|rien|niente|nulla|kein\w*)\b"#))
    }

    /// "Delete the duplicates but don't remove the originals": an order to delete, and a no about something else.
    /// `before` and `after`: what stands around `ban`, the no and its verb. "Remove the song from the playlist but don't
    /// delete the file" orders no deleting.
    private static func sparesOnlySome(_ before: String, _ ban: String, _ after: String) -> Bool {
        let order = matches(ban, #"\bremov(e|ed|ing)$"#) ? "delete|erase|remove|trash" : "delete|erase|trash"
        guard matches(before, #"(^|[.,;:!?\n]\s*|\b(and|then|please|just|also)\s+)("# + order + #")\b"#),
              let named = after.range(of: #"^\s+(any of )?(the|my|our|his|her|its|their)\s+\w+"#, options: [.regularExpression, .caseInsensitive]),
              let thing = after[named].split(separator: " ").last else { return false }
        return !matches(before, #"\b"# + NSRegularExpression.escapedPattern(for: String(thing)) + #"\b"#)
            && !matches(String(after[named.upperBound...]), #"^[^.,;!?\n]*\b(until|till|before|unless|without|yet|now)\b"#)
    }

    private static let foreignDeleting = #"\b(b[oó]rr[aeo]\w*|elim[ií]n[aeo]\w*|supprim\w+|(ge)?lösch\w*|apagu?[aeo]\w*|exclu(a|as|am|ir|indo)|удал\w+|verwijder\w*|usuwa\w*|usuń|(meng)?hapus\w*|(di)?hapus|xóa|xoá|radera\w*|hata(o|na)?)\b|"#
        + "删除|刪除|删掉|削除|消さ|삭제|지우|حذف|تحذف|हटा|मिटा|डिलीट"

    /// Words added to a running task that may narrow it ("leave the PDFs alone", "only the old ones").
    static func limits(_ request: String) -> Bool {
        matches(plain(request), #"\b(\w+n't|dont|not|no|nothing|never|without|mat|nahi|leave|keep|skip|except|only|just|instead|wait|hold|stop|cancel|unless|until|before|first)\b"#)
            || matches(plain(request), foreignNo)
    }

    /// The request says not to send or post yet ("don't send", "draft a reply", "without sending").
    static func forbidsSending(_ request: String) -> Bool {
        let text = plain(request)
        if matches(text, holdsBackSending) || matches(text, foreignSending) && matches(text, foreignNo) { return true }
        // Any other word about a draft holds back: asking once too often is better than sending one.
        let rest = text.replacingOccurrences(of: sendsADraft, with: " ", options: [.regularExpression, .caseInsensitive])
        return matches(rest, #"\bdrafts?\b"#)
    }

    /// The request says in so many words not to send, or asks for a draft and no more. `forbidsSending` also counts
    /// "don't forget to attach it" and "email the draft proposal", which here would hold back a send the user asked for.
    static func forbidsAnySend(_ request: String) -> Bool {
        let text = plain(request)
        let verb = #"(send(ing)?|post(ing)?|publish(ing)?|tweet(ing)?)\b"#
        // "Raj didn't reply" and "the email" tell of something; "don't reply yet" holds back.
        let other = #"(?<!\b(the|a|an|my|his|her|this|that|your)\s)(e-?mail(ing)?|reply(ing)?|forward(ing)?|submit(ting)?)\b"#
        let no = #"\b(don'?t|do\s+not|never|nahi|without)\b(?!\s+(forget|hesitate|fail|worry|wait|mind|stop|ask|check|confirm|tell|bother|warn)(ing)?\b)"#
        // "Don't open the attachment and send it to Raj" gives two orders.
        let another = #"\b(just|but|until|so|then|and)\b"#
        if matches(text, refusing + "(" + verb + #"|be\s+(sent|posted|published)\b)"#)
            || matches(text, no + "((?!" + another + #")[^.,;!?\n]){0,60}?\b("# + notNamed + verb + "|" + other + ")")
            || matches(text, #"\bbefore\s+(it goes|sending|posting|publishing|you\s+(\w+\s+){0,2}(send|post|publish|tweet))\b"#)
            || matches(text, #"\b(send|post|publish|tweet)\s+nothing\b|\bmat\s+(bhej\w*|kar\w*|do|dena|post|send)\b|\bbhej\w*\s+mat\b(?!\s+ko\b)"#)
            || matches(text, foreignSending) && matches(text, foreignNo) { return true }
        // "Draft replies to my mail", "save it as a draft", "send me a draft". Not "send Raj a draft" or "the draft proposal".
        let draftOnly = #"(^\W*|[.,;!?\n]\s*|\b(and|then|please|just|also|you|to|only|but)\s+)draft(ing)?\s+\w|\b(as|in|into|to)\s+((a|my|the)\s+)?drafts?\b|"#
            + #"\bdrafts?\s+(only|folder)\b|\b(only|just)\s+(a\s+)?draft\b|\b(send|show|give|write|make|prepare|create|want|need)\s+((me|us)\s+)?an?\s+draft\b"#
        let rest = text.replacingOccurrences(of: sendsADraft, with: " ", options: [.regularExpression, .caseInsensitive])
        guard let draft = rest.range(of: draftOnly, options: [.regularExpression, .caseInsensitive, .backwards]) else { return false }
        // "Draft an email and send it" wants it sent; "send Sam the report, keep it in draft" and "then send me a copy" do not.
        return !matches(String(rest[draft.upperBound...]), #"([.,;!?\n]|\b(and|then|please|also|now)\s)\s*(send|post|publish|tweet)\b(?!-|\s+(me|us)\b)"#)
    }

    /// "this blog post" and "her tweet" are things, not orders.
    private static let notNamed = #"(?<!\b(a|an|the|this|that|my|his|her|its|our|your|their|last|latest|every|each|blog)\s)"#
        + #"(?<!\b(a|an|the|this|that|my|his|her|its|our|your|their|last|latest|every|each)\s((?!(and|then|to|please|or|also|now)\b)\w){1,20}\s)"#
    /// "What did Raj send me?" asks about a message. "Can you send it?" asks for one.
    private static let asking = #"\b(what|who|whom|whose|when|why|where|which|how|did|does|kya|kisne|kab|kaun|kyu\w*)\b|"#
        + #"^\s*(is|are|was|were|has|have|had|should|do (i|we|you|they)|(can|could|will|would)\s+(?!(you|u|we)\b)\w)"#

    /// What people ask to have done with a text they put beside it.
    private static let handling = #"(summari[sz]e|translate|explain|proofread|rewrite|rephrase|what (does|do|is)|(reply to|answer) (this|it))\b"#
    /// A quoted line, a mail header, a greeting or a sign-off on a line of its own.
    private static let pastedLine = #"^\s*(>|(from|sent|date|subject|cc)\s*:|(hi|hello|hey|dear)\b[^\n]{0,40},\s*$|((best|kind|warm) )?regards\b|(thanks|cheers|sincerely)[^\n]{0,10},\s*$)"#

    /// The user telling Glide what to do, without what they quoted or pasted beside it: that can hold somebody else's order.
    /// shortcut: pasted text is told by its shape; upgrade to marking what was pasted in the message box.
    static func ownWords(_ request: String) -> String {
        // Before the apostrophes are made one kind, which turns the backticks of a code block into them. No quote reaches past the
        // next opening mark, so a long paste with unpaired marks takes no longer than another.
        let unquoted = spokenText(request, limit: .max)
            .replacingOccurrences(of: #"```[\s\S]*?(```|$)|"[^"\s]*\s[^"]*"|“[^“”\s]*\s[^“”]*”|„[^„“”\s]*\s[^„“”]*[“”]|«[^«»\s]*\s[^«»]*»"#, with: " … ", options: .regularExpression)
        let text = straightApostrophes(unquoted)
            .replacingOccurrences(of: #"(?<!\w)'(?=([^'\n]|(?<=\w)'(?=\w))*\s)([^'\n]|(?<=\w)'(?=\w))+'(?!\w)"#, with: " … ", options: .regularExpression)
            .replacingOccurrences(of: #"^\W*(hi|hello|hey|dear)\s+glide\b[\s,.!]*"#, with: "", options: [.regularExpression, .caseInsensitive])
        var lines = text.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines)
        // A greeting to nobody by name is said to Glide, unless the rest is a mail too.
        if lines.count > 1, matches(lines[0], #"^\s*(hi|hello|hey)( there)?\s*[,.!]*\s*$"#), !lines.dropFirst().contains(where: { matches($0, pastedLine) }) {
            lines = Array(lines.dropFirst().drop { $0.allSatisfy(\.isWhitespace) })
        }
        let own: String
        if lines.count > 1, let last = lines.last, matches(last, #"^\W*((please|can you|could you|glide)\W+)*"# + handling) {
            own = last
        } else if lines.count > 1, matches(lines[0], #"^\W*((please|can you|could you|glide)\W+)*"# + handling) {
            own = lines[0]
        } else {
            let paragraphs = lines.split { $0.allSatisfy(\.isWhitespace) }
            var kept = Array((paragraphs.first ?? []).prefix { !matches($0, pastedLine) })
            // A later paragraph is the user's own only when it goes on from the one before ("Then send it"), nothing was
            // announced there, and no line anywhere looks pasted.
            if !lines.contains(where: { matches($0, pastedLine) }) {
                for paragraph in paragraphs.dropFirst() {
                    guard let last = kept.last, !matches(last, #"[:…]\s*$"#), !kept.contains(where: { matches($0, #"\b"# + handling) }),
                          let first = paragraph.first, matches(first, #"^\W*(and|then|also|next|finally|lastly|after (that|this)|afterwards)\b"#) else { break }
                    kept += paragraph
                }
            }
            own = kept.joined(separator: "\n")
        }
        guard let given = own.range(of: #"\b"# + handling + #"[^:\n]{0,80}:"#, options: [.regularExpression, .caseInsensitive]) else { return own }
        return String(own[..<given.upperBound])
    }

    /// Whether the verb is told to Glide somewhere, and not only part of a question.
    private static func orders(_ request: String, _ verb: String) -> Bool {
        let text = ownWords(request)
        guard let regex = try? NSRegularExpression(pattern: verb, options: .caseInsensitive) else { return false }
        let whole = text as NSString
        let all = NSRange(location: 0, length: whole.length)
        var starts = clauseStart.matches(in: text, range: all).map { NSMaxRange($0.range) }[...]
        var clause = 0, judged: Int?
        for found in regex.matches(in: text, range: all) {
            while let next = starts.first, next <= found.range.location { clause = starts.removeFirst() }
            // What asks before the first verb of a clause also stands before its others. Looking back again for each one
            // froze the app on a long paste.
            guard clause != judged else { continue }
            judged = clause
            if !matches(whole.substring(with: NSRange(location: clause, length: found.range.location - clause)), asking) { return true }
        }
        return false
    }
    private static let clauseStart = try! NSRegularExpression(pattern: #"[.,;:!?\n]|\b(and|then|so|but|please)\b"#, options: .caseInsensitive)

    /// What the user's own words already permit, once each. Paying is never among them.
    static func granted(by request: String, askBeforeSending: Bool, forbidden: Bool? = nil) -> Set<Risk> {
        if request.hasPrefix("(heard hands-free)") { return [] }
        var allowed: Set<Risk> = []
        if orders(request, #"\b(send|bhej\w*)\b"#) { allowed.insert(.send) }
        if orders(request, notNamed + #"\b(post|publish|tweet)\b"#) { allowed.insert(.post) }
        if orders(request, #"\b(delete|erase|empty (the )?(trash|bin)|move\b.{0,60}?\bto (the )?(trash|bin)|trash (it|this|that|these|those|them|the))\b"#),
           !forbidsDeleting(request) { allowed.insert(.delete) }
        for (risk, order) in [(Risk.send, foreignSend), (.post, foreignPost), (.delete, foreignDelete)]
        where matches(ownWords(request), order) && !matches(plain(request), foreignNo) { allowed.insert(risk) }
        if askBeforeSending || (forbidden ?? forbidsSending(request)) { allowed.subtract([.send, .post]) }
        return allowed
    }

    private static let payVerb = #"\b((?<!best )buy(?!\s+(ratings?|signals?|box|list|buttons?|now\s+buttons?|orders?|side)\b)|purchase(?!\s+(history|orders?|receipts?|dates?|prices?|lists?|details|confirmations?|requests?)\b)|donate|"#
        + #"pay\s+(?!(attention|more|close|special|respects?|heed|no|slips?|stubs?|raises?|rises?|gap|scale|grade|period|check|day|now\s+button)\b)\S|(?<=\band |\bthen )pay(?=\s*($|[.,;!]))|"#
        + #"check\s?out(?=\s*($|[.,;!]|with\b|using\b|now\b|and\b|for me\b|(the|my) (cart|basket|order)\b))|"#
        + #"subscribe\b(?!.{0,60}\b(newsletter|channel|mailing list|feed|rss|calendar|updates)\b)|place\s+(an|the|my|a|this|that)\s+(order|bid)|top\s+up|"#
        + #"renew\s+(my|the|our|this)\s+(\S{1,20}\s+){0,2}(subscription|membership|plan|licen[cs]e|domain|policy|insurance|pass)\b|"#
        // Arranging what a document or an app holds, which is no shopping.
        + #"(order|reorder(?!\s+(\S+\s+){0,3}(slides?|pages|sections?|chapters?|paragraphs?|playlists?|songs?|tracks?|layers?|cards?|columns?|rows?|tabs?|lists?|items?|files?|photos?|pictures?|images?|clips?|scenes?|frames?|icons?|bookmarks?|questions?|fields?|steps?|tasks?|widgets?|menus?)\b))\s+(?!((an?|the|my|this|that|these|those|all)\s+)?(by|of|in|to|files?|lists?|rows?|columns?|items?|results?|tabs?|photos?|status|history|number|details|page|form|confirmation)\b)"#
        + #"(?!.{0,60}\b(by|alphabetically|chronologically|newest|oldest)\b)\S|"#
        + #"book\b.{0,30}?\b(flights?|tickets?|hotels?|cabs?|taxis?|trains?|airbnb|cinema)\b|"#
        + #"(send\s(?!(me|us)\b)(\S{1,20}\s){0,2}|(transfer|wire)\b.{0,40}?)([$€£₹¥]\s?\d[\d.,]*|\d+\s?(dollars?|euros?|rupees|rs|usd|eur|gbp|inr|bucks|pounds)\b|(money|funds)\b)(?=\s*($|[.,;!?]|(to|from|via|by|with|using|on|through|over|and|for|now|today)\b)))"#
    /// Where a clause that tells Glide to do something begins. Anywhere else the verb is a noun or somebody else's: "the last
    /// purchase", "people buy", "should I pay".
    private static let payStart = #"(^|[.,;!?\n]\s*|\b(and|then|please|just|also|help me|(can|could|would|will) you|^(hey )?glide)\s+)$"#
    /// Told to Glide ("I want you to buy it"), or Glide's own question about it ("Would you like me to pay it?").
    private static let payWanted = #"\b((want|need|like)\s+you|(do|would)\s+you\s+(want|like)(\s+me)?)\s+to\s+$"#
    /// The words before it are what to tell somebody, or what the user has in mind ("I want to buy a laptop"), not what to do.
    private static let paySaid = #"\b(say(ing|s)?|tell(ing)?\s+\w+|remind\w*|note)\b[^.!?\n]{0,40}$|(?<!\byou )\b(wants?|needs?|have|has|like|going|trying)\s+to\b[^.,;!?\n]*$"#
    private static let payNo: String = {
        let no = #"\b(don'?t|do\s+not|never|without|not|no|nothing|stop|before|until|unless|instead\s+of|\w+n't)\b"#
        let verb = #"\b(pay\w*|buy\w*|bought|purchas\w*|(re)?order\w*|check(ing)?\s?out|book(ing)?|subscrib\w*|donat\w*|renew\w*|transfer\w*|spend\w*)\b"#
        // A comma or "just" ends what the no is about ("don't ask me, just buy it"), unless a list goes on with "or".
        return no + #"((?!\b(just|but)\b)[^.,;!?\n]){0,60}?"# + verb + "|" + no + #"[^.!?\n]{0,100}?\bn?or\b[^.!?\n]{0,30}?"# + verb
            + #"|\b(don'?t|do\s+not|never)\s*,[^.!?\n]{0,80}?"# + verb
    }()
    /// Many of these words are also nouns ("la compra", "la commande", "el pago"), so on their own they count only as an order:
    /// at the start of a sentence or after "and", with what to buy behind them.
    private static let foreignPay = #"\b((có|co)mpra(lo|la|me|los|las)|p[áa]ga(lo|la)|acquistal[oa]|ordinami|achète-\w+|commande-moi|kharid (do|lo)|kharido|order kar(o|do| do)|satın al|belikan|pesankan)\b|"#
        + #"(^|[.,;!?\n]\s*|\b(y|e|et|und|и|en|i|ve|dan|và|och|luego|puis|dann|por favor|bitte|please)\s+)(compra|compre|paga|pague|achète|achetez|paie|paye[sz]?|commande[sz]?|kaufe?|bezahle?|bestelle?|acquista|"#
        + #"купи(те)?|оплати(те)?|закажи(те)?|koop|betaal|bestel|kup|zapłać|zamów|öde|bayar(kan)?|mua|thanh toán|köp|betala|beställ)\s+(?!(de|del|des|du|der|av|van|npm)\b)\S|"#
        + #"(购买|購買|支付|付款|下单|下單)(?!记录|記錄|历史|歷史|宝|寶|方式|页|頁|清单|清單|按钮|按鈕|功能)|(帮我|幫我|请|請|给我|給我|替我)(买|買)|買って|購入して|注文して|支払って|사줘|구매해|결제해|주문해|اشتر |ادفع |खरीद(ो|ें| दो| दें| लो)|भुगतान कर|ऑर्डर कर"#

    /// Any form of paying or buying in those languages, for a request that says not to.
    private static let foreignPayTalk = #"\b(pag[aouiéá]\w*|compr[aeé]\w*|pa[iy]e\w*|ach[eè]t\w*|command[eo]\w*|(be)?zahl\w*|(ein)?kauf\w*|bestell?\w*|acquist\w*|ordin(a|o|are|ami|arlo|arla|iamo)|"#
        + #"купи\w*|покупа\w*|плати\w*|оплач\w*|оплати\w*|заказ\w*|закаж\w*|koop\w*|kop\w*|betaal\w*|kup\w*|płac\w*|zapłac\w*|zamawia\w*|satın|öde\w*|sipariş|(mem)?beli(kan|lah)?|bayar\w*|pesan\w*|mua|thanh toán|köp\w*|betala\w*|beställ\w*|kharid\w*)\b|"#
        + "购买|購買|支付|付款|下单|下單|买|買|支払|購入|注文|사지|구매|결제|주문|اشتر|شراء|ادفع|دفع|खरीद|भुगतान"

    /// What a request says about spending money: true when it asks for it, false when it says not to, nil when it says neither.
    /// In doubt nil, so that Glide asks.
    static func wantsToPay(_ request: String) -> Bool? {
        let text = plain(request)
        if matches(text, payNo) { return false }
        if matches(text, foreignPayTalk), matches(text, foreignNo) { return false }
        let own = ownWords(request)
        if matches(own, foreignPay) { return true }
        guard let regex = try? NSRegularExpression(pattern: payVerb, options: .caseInsensitive) else { return nil }
        let whole = own as NSString
        let asks = regex.matches(in: own, range: NSRange(location: 0, length: whole.length)).contains { found in
            let before = whole.substring(to: found.range.location)
            // Cut, the first word left would look like the start of the request.
            let near = before.utf16.count > 80 ? "…" + String(before.suffix(80)) : before
            return (matches(near, payStart) || matches(near, payWanted)) && !matches(near, paySaid)
        }
        return asks ? true : nil
    }
}

/// The one place text bound for a confirmation card is made safe to read: anything that can hide or reorder
/// what the dialog says (control, bidi, zero-width, separators, private-use, unassigned) becomes a visible marker.
enum ConfirmText {
    static func isHidden(_ s: Unicode.Scalar) -> Bool {
        switch s.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned, .surrogate: return true
        default: return false
        }
    }

    static func clean(_ text: String) -> String {
        var out = ""
        for s in text.unicodeScalars {
            if s == "\n" { out += "↵" } else if isHidden(s) { out += "‹U+" + String(format: "%04X", s.value) + "›" } else { out.unicodeScalars.append(s) }
        }
        return out
    }
}

/// Opening an address the user's own words did not contain is how a web page can steer Glide: its text reaches the model.
enum WebAddress {
    private static let fileExtensions: Set<String> = [
        "txt", "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "png", "jpg", "jpeg", "gif", "heic", "md", "csv", "zip",
        "app", "key", "pages", "numbers", "mov", "mp4", "mp3", "m4a", "rtf", "json", "xml", "js", "py", "swift", "sh", "dmg", "pkg",
    ]

    /// How a person would say it: "youtube dot com" is youtube.com. Scheme and www are not part of what counts.
    static func said(_ request: String) -> String {
        var s = request.lowercased()
        for (spoken, written) in [(#"\s+dot\s+"#, "."), (#"\s+slash\s+"#, "/"), (#"\s+(dash|hyphen)\s+"#, "-"), (#"https?://"#, ""), (#"\bwww\."#, "")] {
            s = s.replacingOccurrences(of: spoken, with: written, options: .regularExpression)
        }
        return s
    }

    /// Links that only show a page or a draft in a known app and run nothing. Calls and meetings (tel, facetime,
    /// zoommtg) reach other people at once, and editor or terminal links (vscode, ssh, shortcuts) can run code, so they ask.
    private static let harmlessSchemes: Set<String> = ["x-apple.systempreferences", "mailto", "sms", "maps", "itms-apps", "macappstore"]

    private enum Kind {
        case web(host: String?, userInfo: Bool)
        case harmless
        case other
    }

    /// Nil for app names, paths and files.
    private static func kind(_ target: String) -> Kind? {
        let t = target.trimmingCharacters(in: .whitespacesAndNewlines)
        // "youtube.com:8080" reads as the scheme "youtube.com", so it asks: telling it from a dotted app scheme is not safe.
        let hasScheme = t.range(of: #"^[a-zA-Z][a-zA-Z0-9+.-]*:"#, options: .regularExpression) != nil
        if !hasScheme {
            guard t.range(of: #"^(www\.)?[a-z0-9][a-z0-9-]*(\.[a-z0-9-]+)+(:\d+)?([/?#].*)?$"#, options: [.regularExpression, .caseInsensitive]) != nil,
                  let c = URLComponents(string: "https://" + t), let host = c.host?.lowercased() else { return nil }
            let tld = host.split(separator: ".").last.map(String.init) ?? ""
            let ip = host.range(of: #"^\d{1,3}(\.\d{1,3}){3}$"#, options: .regularExpression) != nil
            // The system tool opens whatever NativeParser calls a domain as a website, so "evil.app/x" is one here too.
            let website = NativeParser.isDomain(t.lowercased()) || (tld.count >= 2 && tld.allSatisfy(\.isLetter) && !fileExtensions.contains(tld))
            guard ip || website else { return nil }
            return .web(host: host, userInfo: c.user != nil || c.password != nil)
        }
        guard let c = URLComponents(string: t), let scheme = c.scheme?.lowercased() else { return .other }
        if scheme == "file" { return nil }
        if scheme == "http" || scheme == "https" {
            // "youtube.com." is the same site as "youtube.com".
            let host = c.host.map { $0.lowercased().hasSuffix(".") ? String($0.lowercased().dropLast()) : $0.lowercased() }
            return .web(host: host, userInfo: c.user != nil || c.password != nil)
        }
        return harmlessSchemes.contains(scheme) ? .harmless : .other
    }

    private static func contains(_ said: String, host: String) -> Bool {
        let isHostChar: (Character) -> Bool = { $0.isLetter || $0.isNumber || $0 == "-" }
        var from = said.startIndex
        while let r = said.range(of: host, range: from..<said.endIndex) {
            let before = r.lowerBound == said.startIndex ? nil : said[said.index(before: r.lowerBound)]
            let after = r.upperBound == said.endIndex ? nil : said[r.upperBound]
            let afterIsMoreHost = after.map { isHostChar($0) || ($0 == "." && said[r.upperBound...].dropFirst().first.map(isHostChar) == true) } ?? false
            if !(before.map { isHostChar($0) || $0 == "." } ?? false), !afterIsMoreHost { return true }
            from = r.upperBound
        }
        return false
    }

    private static let notSiteNames: Set<String> = ["the", "my", "a", "an", "up", "me", "it", "this", "that", "new", "app", "page", "site", "website",
        // App names are not site names: "open mail" opens the Mail app, never mail.com.
        "mail", "notes", "terminal", "settings", "calendar", "photos", "messages", "music", "maps", "contacts", "reminders", "finder",
        "preview", "books", "podcasts", "news", "stocks", "home", "weather", "clock", "calculator", "facetime", "safari", "chrome",
        "slack", "zoom", "teams", "discord", "whatsapp", "telegram", "signal", "xcode", "system"]

    /// "open youtube" means youtube.com. Only the word right after an opening verb counts, so "check my mail" is not mail.com.
    private static func named(_ said: String, label: String) -> Bool {
        guard !notSiteNames.contains(label) else { return false }
        let pattern = #"\b(open|go to|visit|launch)\s+"# + NSRegularExpression.escapedPattern(for: label) + #"(?![\w.-])"#
        return said.range(of: pattern, options: .regularExpression) != nil
    }

    /// The site of a web address; nil for anything else, and for one with a user name in it, which can pose as another site.
    static func host(_ target: String) -> String? {
        guard case let .web(host, userInfo)? = kind(target), !userInfo else { return nil }
        return host
    }

    /// "www.shop.co.uk" and "pay.shop.co.uk" are both shop.co.uk.
    /// shortcut: told by the length of the endings, so two shops on one host for shops ("a.github.io") count as one; upgrade to the public suffix list.
    static func site(_ host: String) -> String {
        let labels = host.lowercased().split(separator: ".")
        guard labels.count > 2, labels.last?.allSatisfy(\.isNumber) == false else { return host.lowercased() }
        let shared = labels[labels.count - 1].count == 2 && labels[labels.count - 2].count <= 3
        return labels.suffix(shared ? 3 : 2).joined(separator: ".")
    }

    /// Typed text a browser would open rather than search for: a site, or a link of any kind ("javascript:…"). "TODO: call" is neither.
    static func opensSomething(_ text: String) -> Bool {
        host(text) != nil || text.range(of: #"^\s*[a-zA-Z][a-zA-Z0-9+.-]*:\S+\s*$"#, options: .regularExpression) != nil
    }

    /// "site:example.com shoes" looks like a link but is a search.
    static func isSearch(_ text: String) -> Bool {
        text.range(of: #"^\s*(site|define|filetype|intitle|inurl|intext|related|before|after):"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// True for a web address whose host the request did not say, or a link that can run something.
    /// App names, paths and harmless links are never one. Relaxed mode skips the question for web addresses only.
    static func needsConfirmation(_ target: String, request: String, ultraFree: Bool = false) -> Bool {
        guard let kind = kind(target) else { return false }
        switch kind {
        case .harmless: return false
        case .other: return true
        case let .web(host, userInfo):
            if ultraFree { return false }
            guard let host, !userInfo else { return true }
            // Overheard hands-free speech is not the user naming an address.
            let said = request.hasPrefix("(heard hands-free)") ? "" : said(request)
            let bare = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
            if contains(said, host: bare) || (bare == "mail.google.com" && named(said, label: "gmail")) { return false }
            let labels = bare.split(separator: ".")
            return !(labels.count == 2 && labels[1] == "com" && named(said, label: String(labels[0])))
        }
    }

    private static let programExtensions: Set<String> = ["command", "sh", "tool", "terminal", "pkg", "mpkg", "scpt", "scptd", "applescript", "workflow", "action"]

    /// Whether opening this starts a program: the file, or the app it is opened with.
    static func runsProgram(_ action: Action) -> Bool {
        guard case let .open(target, app) = action else { return false }
        return runsProgram(target) || app.map { runsProgram($0) } == true
    }

    /// A folder that is there, which a terminal only opens. A bundle such as an app is not one.
    static func isFolder(_ target: String) -> Bool {
        let path = ((target.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath as NSString).standardizingPath
        var isDirectory: ObjCBool = false
        return path.hasPrefix("/") && FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
            && !NSWorkspace.shared.isFilePackage(atPath: path)
    }

    /// A file whose opening runs something: a script, an installer, a workflow, or an app outside the system folders.
    static func runsProgram(_ target: String) -> Bool {
        var path = (target.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
        if let url = URL(string: path), let scheme = url.scheme {
            guard scheme.lowercased() == "file" else { return false }
            path = url.path
        }
        path = (path as NSString).standardizingPath
        let ext = (path as NSString).pathExtension.lowercased()
        var isDirectory: ObjCBool = false
        if path.hasPrefix("/"), FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue,
           !MacDesktop.documents.contains(ext), FileManager.default.isExecutableFile(atPath: path) { return true }
        if ext == "app" { return path.contains("/") && !path.hasPrefix("/Applications/") && !path.hasPrefix("/System/") }
        return programExtensions.contains(ext)
    }
}

/// What typing text may do. Decided from the text and the control it lands in, before any key is sent.
enum TypedRules {
    enum Verdict: Equatable {
        case allow
        case confirm(String)
        case deny(String)
    }

    static let maxInCodeApp = 2_000
    static let passwordRefusal = "Glide never types into a password field. Ask the user to type it themselves."
    static let shellRefusal = "That text is a dangerous shell command, so it was not typed: it can delete files, change the system or run code nobody checked. "
        + "Tell the user which command it was and why, so they can run it themselves if they want it."
    /// Every repeat is bounded or possessive: the model's text reaches these, and a running match cannot be cancelled.
    static let shell = [
        #"\brm\s++(?:-\S*+\s++){0,100}?(?:-(?=[a-z]*?r)[a-z]++\b|--recursive\b)"#, #"\bsudo\b"#, #"\bmkfs\b"#,
        #"\bdd\s++(?:\S*+\s++){0,100}?(?:if|of)="#, #":\(\)\s*+\{"#,
        // rm spelled by brace expansion ({rm,-rf,~}) or by a glob (/bin/r? -rf, r[m], [r]m).
        #"\{(?:[^{}\s]{0,100}/)?rm\s*+,"#,
        #"(?<![\w.$-])(?:r(?:[?*]|\[[^\]\s]{1,10}\])|(?:[?*]|\[[^\]\s]{1,10}\])m)\S{0,10}\s++-[a-z]"#,
        // Anything piped into a shell: curl | sh, base64 -d | bash.
        #"\|\s*+(?:\S{0,100}/)?(?:ba|z)?sh\b"#,
        #"\b(?:ba|z)?sh\s++(?:-\w++\s++){0,20}?-(?=\w*?c)\w++\s.{0,400}?(?:\$\(|`)"#,
        #"\b(?:ba|z)?sh\s++<\(\s*+(?:curl|wget)\b"#,
        #"\bosascript\s++(?:\S*+\s++){0,50}?-[es]\b"#,
        #"\b(?:python[\d.]{0,10}|perl|ruby)\s++(?:\S*+\s++){0,20}?-[ce]\b.{0,400}?(?:curl|wget|os\.system|subprocess|exec|eval|__import__)"#,
        #"\bfind\s.{0,400}?\s-(?:delete\b|(?:exec|execdir|ok|okdir)\s++(?:\S{0,100}/)?(?:rm|unlink|rmdir|shred)\b)"#,
        #"\bch(?:mod|own)\s++(?:\S*+\s++){0,50}?-\w*?R"#,
        #"\bdiskutil\s+(?:erase|secureErase|zeroDisk|randomDisk|partitionDisk|reformat)"#, #"csrutil\s+disable"#,
        // An AI agent started with its own questions switched off would act on the Mac with nobody checking.
        #"\b(?:claude|codex|gemini|agy)\s.{0,200}?(?:(?<=\s)--(?:allow-)?dangerously[\w-]|(?<=\s)--yolo\b|--approval-mode[= ]\s?yolo\b|(?<=\s)--full-auto\b|(?<=\s)(?:--ask-for-approval|-a)[= ]\s?never\b|approval_policy\s?=\s?never\b|\bdanger-full-access\b|--permission-mode[= ]\s?bypassPermissions\b)"#,
    ].joined(separator: "|")
    /// Shell syntax that can hide a second command in one line: substitution, variables, pipes, chaining, redirects,
    /// brace and glob expansion and the home folder, words that run or define other text, and commands that destroy work.
    /// Plain commands after one yes pass; these ask again. Only reached for text of at most `maxInCodeApp` characters.
    /// shortcut: shell state from an approved line (a function named like a plain word) can still carry a later plain line; upgrade to exact-text approval.
    static let chaining = #"[|;&<>`${}*?\[\]~^]|(?:^|\s)!|^\s*+(?:\.|r)(?:\s|$)|\b(?:eval|exec|execdir|xargs|source|env|alias|function|unlink|fc|hash|truncate|tee|nc|ncat|netcat|socat|npx|bunx|uvx|grm|gfind|gshred)\b|-ok(?:dir)?\b|"#
        + #"\b(?:curl|wget)\b.{0,200}?(?:\s-[a-zA-Z]*[oOTd]|\s--(?:data|upload-file|output))|\b(?:node|deno|bun)\b.{0,200}?\s(?:-e|--eval)\b|\b(?:python[\d.]{0,10}|perl|ruby)\b.{0,200}?\s-[ce]\b|\bpnpm\s+dlx\b|\bpipx\s+run\b|"#
        + #"\b(?:pip3?|brew|npm|gem|cargo)\s+install\b|\b(?:ba|z)?sh\s+[^-\s]|\bosascript\s+[^-\s]|\bopen\b.{0,200}?\.(?:command|sh|app)\b|\bcp\s+/dev/null\b|\bsed\b.{0,200}?\s-(?:[a-zA-Z]*i|-in-place)|"#
        + #"\bdiskutil\s+(?:apfs\s+delete\w*|eraseVolume)\b|"#
        + #"\bgit\b.{0,200}?\b(?:reset\b.{0,200}?--hard|clean\b.{0,200}?(?:\s-[a-zA-Z]*f|--force)|push\b.{0,200}?(?:\s-[a-zA-Z]*f|--force|\s\+\S|\s:\S|--delete\b|--mirror\b|\s-d\b)|checkout\b.{0,200}?(?:\s--(?:\s|$)|\s\.(?:\s|$)|\s-f\b|--force\b)|restore\b|config\b|branch\b.{0,200}?\s-D\b|stash\s+clear\b|reflog\s+expire\b|switch\b.{0,200}?--discard-changes\b)|"#
        // One plain command that deletes, reaches the network, changes the Mac or starts a downloaded file. Only as the
        // command itself, since a prompt typed to an AI in a terminal may have these words in it. macOS also finds "RM".
        + #"^\s*+(?:\w++=\S*+\s++){0,9}(?:(?:command|builtin|nohup|time|nice|exec|caffeinate|timeout|stdbuf)\s++(?:(?:-\S++|\d++[smhd]?)\s++){0,5}){0,5}(?:(?i:\S{0,200}/)?(?i:rm(?=.{0,2000}?(?:\s-|/))|mv|scp|rsync|sftp|ssh|launchctl|crontab|security(?=\s+[a-z]+-)|defaults(?=\s+(?:-\w+\s+(?:\S+\s+)?)?(?:write|delete|import|rename)))(?:\s|$)|\.\.?/\S)"#
    /// Compiled once; a pattern that fails to compile treats every text as matching, so a typo cannot switch the rules off.
    private static let shellRegex = compiled(shell, options: [.caseInsensitive])
    private static let chainingRegex = compiled(chaining, options: [])

    static func compiled(_ pattern: String, options: NSRegularExpression.Options) -> NSRegularExpression? {
        do { return try NSRegularExpression(pattern: pattern, options: options) } catch {
            assertionFailure("invalid safety pattern: \(error)")
            return nil
        }
    }

    private static func matches(_ regex: NSRegularExpression?, _ text: String) -> Bool {
        guard let regex else { return true }
        return regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    /// Terminals, editors, IDEs, automation tools, launchers and AI apps: what is typed there can run.
    /// Matched against bundle ids and app names; the short words are anchored so Descript and Vimeo are not among them.
    static let codeApps = #"(term|shell|console|iterm|warp|kitty|ghostty|alacritty|wezterm|hyper\b|tabby|script ?editor|script ?debugger|(^|\.)script|automator|vscode|vscodium|visual studio|todesktop|cursor|windsurf|exafunction|jetbrains|pycharm|python|com\.apple\.dt\.|xcode|dev\.zed|^zed$|sublime|panic\.nova|textmate|bbedit|emacs|(^|\.|mac|n)vimr?\b|android\.studio|anthropic|openai|raycast|alfred|shortcuts|workflow|keyboardmaestro|hammerspoon|bettertouchtool|jupyter|rstudio|docker)"#
    private static let extraCodeApps: Set<String> = [
        "com.mitchellh.ghostty", "dev.warp.Warp-Stable", "net.kovidgoyal.kitty", "com.github.wez.wezterm", "com.anthropic.claudefordesktop",
        "dev.herdr.app", "com.philandro.anydesk",
    ]

    static func runsCode(_ bundle: String) -> Bool {
        !bundle.isEmpty && (extraCodeApps.contains(bundle) || bundle.range(of: codeApps, options: [.regularExpression, .caseInsensitive]) != nil)
    }

    /// An app as `open` is given it: a name, a path or a bundle id.
    static func namedAppRunsCode(_ name: String) -> Bool {
        runsCode(name) || InstalledApps.bundleID(of: name).map(runsCode) == true
    }

    /// Text typed here is a prompt for the model, so shell syntax and line breaks in it mean nothing.
    static let chatGPT = "com.openai.chat"

    static let maxScanned = 2_000

    /// Combining marks and variation selectors draw nothing of their own: "r\u{301}m" looks like a word the scan cannot read.
    static func isMark(_ s: Unicode.Scalar) -> Bool {
        let category = s.properties.generalCategory
        return category == .nonspacingMark || category == .enclosingMark || s.properties.isVariationSelector
    }

    static func isDangerousShell(_ text: String) -> Bool {
        // shortcut: only the first and last 2,000 code points are scanned, which keeps the bounded patterns fast; an app that
        // can run what is typed refuses more than that before this runs, so there every code point is scanned. Upgrade to linear patterns to scan it all.
        let scalars = text.unicodeScalars
        if scalars.count <= maxScanned { return scan(scalars) }
        return scan(scalars.prefix(maxScanned)) || scan(scalars.suffix(maxScanned))
    }

    private static func scan<S: Sequence<Unicode.Scalar>>(_ part: S) -> Bool {
        var scanned = String.UnicodeScalarView()
        for s in part {
            // Tabs, returns and unusual spaces separate words; turning them into nothing would glue "rm\t-rf" into "rm-rf".
            if s.properties.isWhitespace { scanned.append(" ") } else if !ConfirmText.isHidden(s), !isMark(s) { scanned.append(s) }
        }
        let visible = String(scanned)
            .replacingOccurrences(of: #"\$\{IFS[^}]*\}|\$IFS(\$\d)?"#, with: " ", options: .regularExpression)
        // An empty pair of backticks hides a word ("r``m"), a full pair runs a command, so one copy drops them and one keeps them.
        let copies = [#"[\\'"`]"#, #"[\\'"]"#].map { visible.replacingOccurrences(of: $0, with: "", options: .regularExpression) }
        return copies.contains { matches(shellRegex, $0) }
    }

    /// Quotes and backslashes vanish in the shell, so "ev''al" is eval: both the text and a copy without them are checked.
    static func chainsCommands(_ text: String) -> Bool {
        matches(chainingRegex, text) || matches(chainingRegex, text.replacingOccurrences(of: #"[\\'"]"#, with: "", options: .regularExpression))
    }

    static let pasteQuestion = "Paste into an app that can run it? Glide cannot see what will be pasted."
    static func pasteQuestion(_ text: String) -> String { "Paste this into an app that can run it? “\(text)”" }
    static let keyRefusal = "Keys that type a character are not pressed one by one in an app that can run what is typed. Use a type step for the text."
    private static let navigationKeys: Set<CGKeyCode> = [
        36, 76, 48, 53, 51, 117, 115, 119, 116, 121, 123, 124, 125, 126,
        122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111,
    ]

    /// A key in an app that can run what is typed: navigation, editing and shortcuts pass; a key that types a character
    /// is refused, so the model's text only arrives through `verdict`, which reads it. A key the user asked for passes.
    static func keyVerdict(_ combo: String, userAsked: Bool = false) -> Verdict {
        guard let (code, flags) = try? Keys.parse(combo) else { return .deny(keyRefusal) }
        if userAsked || flags.contains(.maskCommand) || flags.contains(.maskControl) || navigationKeys.contains(code) { return .allow }
        return .deny(keyRefusal)
    }

    static func typesCharacter(_ combo: String) -> Bool { keyVerdict(combo) != .allow }

    static let sessionRefusal = "That key locks the Mac, logs the user out or force-quits apps, and can lose unsaved work. Only the user may press it. Ask them to."

    /// Lock, log out and Force Quit. fn and the left or right side of a modifier make no difference.
    static func endsSession(_ combo: String) -> Bool {
        guard let (code, flags) = try? Keys.parse(combo) else { return false }
        let held = flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift])
        if code == 53 { return held.isSuperset(of: [.maskCommand, .maskAlternate]) }
        guard code == (try? Keys.parse("cmd+q"))?.0 else { return false }
        return held == [.maskCommand, .maskControl] || logsOut(combo)
    }

    static func logsOut(_ combo: String) -> Bool {
        guard let (code, flags) = try? Keys.parse(combo), code == (try? Keys.parse("cmd+q"))?.0 else { return false }
        return flags.intersection([.maskCommand, .maskControl, .maskShift]) == [.maskCommand, .maskShift]
    }

    /// The line a code app may be holding, after a key. Escape, ⌃U and the arrows leave or bring back what was typed,
    /// so only running the line or ⌃C starts a new one.
    /// shortcut: the caret is taken to be at the end, so a line edited in its middle is not followed; upgrade to reading the line on screen.
    static func line(_ line: String, afterKey combo: String, times: Int) -> String {
        guard !line.isEmpty, let (code, flags) = try? Keys.parse(combo) else { return line }
        let held = flags.intersection([.maskCommand, .maskControl, .maskAlternate])
        if held == .maskControl, code == (try? Keys.parse("ctrl+c"))?.0 { return "" }
        guard held.isEmpty else { return line }
        if code == 51 { return String(line.dropLast(max(times, 1))) }
        guard code == 36 || code == 76 else { return line }
        // The shell joins the next line on after a backslash, and waits for more after a pipe or &&.
        if line.hasSuffix("\\") { return String(line.dropLast()) }
        return line.range(of: #"(\||&&)\s*$"#, options: .regularExpression) == nil ? "" : line + " "
    }

    /// Terminals only: `codeApps` also has editors, where these keys and signs mean something else.
    static func isShell(_ app: String) -> Bool {
        app.range(of: #"(terminal|\bterm|shell|console|iterm|warp|kitty|ghostty|alacritty|wezterm|hyper\b|tabby|herdr)"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func isKey(_ combo: String, _ names: [String]) -> Bool {
        guard let given = try? Keys.parse(combo) else { return false }
        let held: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift]
        return names.contains { name in (try? Keys.parse(name)).map { $0.0 == given.0 && $0.1.intersection(held) == given.1.intersection(held) } == true }
    }

    static func completes(_ combo: String) -> Bool { isKey(combo, ["tab", "ctrl+i"]) }
    static func runsLine(_ combo: String) -> Bool { isKey(combo, ["return", "enter", "ctrl+j", "ctrl+m"]) }
    /// Steps after which a terminal still reads the same text line by line.
    static func goesOnTyping(_ action: Action) -> Bool {
        switch action {
        case .type, .wait: return true
        case .key(let combo, _): return runsLine(combo) || isKey(combo, ["delete"])
        default: return false
        }
    }
    /// The keys that bring back or search earlier commands, and the shell's own signs for the same.
    static func recallsHistory(key combo: String) -> Bool { isKey(combo, ["up", "ctrl+p", "ctrl+r", "ctrl+s", "ctrl+o", "alt+.", "alt+p"]) }
    /// Keys that leave the end of the line or cut or bring back more of it than one sign. "right" takes over a suggested command.
    static func editsInside(_ combo: String) -> Bool {
        isKey(combo, ["left", "right", "home", "end", "ctrl+a", "ctrl+b", "ctrl+e", "ctrl+f", "ctrl+k", "ctrl+t", "ctrl+u", "ctrl+w", "ctrl+x", "ctrl+/", "ctrl+-",
                      "alt+left", "alt+right", "ctrl+left", "ctrl+right", "cmd+left", "cmd+right", "alt+b", "alt+f", "alt+d", "alt+t", "alt+delete", "ctrl+delete", "cmd+delete",
                      "forwarddelete", "ctrl+d"])
    }
    static func recallsHistory(_ text: String) -> Bool {
        let shown = text.replacingOccurrences(of: #"'[^'\n]{0,2000}'"#, with: "''", options: .regularExpression)
        return shown.range(of: #"(?<!\\)!([!$*^#?]|-\d)|(?<![\\\w=$\[({])!\w|^\^|(^|[;&|\n]\s*)(fc|r)(\s|$)"#, options: .regularExpression) != nil
    }

    static func isPaste(combo: String) -> Bool {
        guard let (code, flags) = try? Keys.parse(combo) else { return false }
        let command = flags.contains(.maskCommand), control = flags.contains(.maskControl)
        return (command && code == (try? Keys.parse("cmd+v"))?.0)
            || (control && !command && code == (try? Keys.parse("ctrl+y"))?.0)
            || (control && flags.contains(.maskShift) && code == (try? Keys.parse("ctrl+v"))?.0)
    }

    /// A joiner between two emoji draws the one picture they make together (a family, a flag); anywhere else it hides.
    static func hasHiddenCharacter(_ text: String) -> Bool {
        let scalars = Array(text.unicodeScalars)
        let isPicture: (Unicode.Scalar) -> Bool = { $0.value > 0x7F && $0.properties.isEmoji }
        for (i, s) in scalars.enumerated() where ConfirmText.isHidden(s) {
            guard s == "\u{200D}", i > 0, i + 1 < scalars.count, isPicture(scalars[i + 1]) else { return true }
            let before = scalars[i - 1] == "\u{FE0F}" && i > 1 ? scalars[i - 2] : scalars[i - 1]
            if !isPicture(before) { return true }
        }
        return false
    }

    /// What a title bar, tab strip or splitter is made of; text, groups and an unread element are not among them.
    private static let frameRoles: Set<String> = ["AXWindow", "AXToolbar", "AXTabGroup", "AXRadioButton", "AXSplitter"]

    /// A drag that moves, resizes or splits the window it starts and ends in carries nothing into the app.
    /// shortcut: a title-bar drag is told by place (the top 40 pt, or 8 pt from a side or the bottom edge) and by a frame
    /// role at the start; a tab dragged within its own window passes too. Upgrade to reading the start element's subrole.
    static func movesItsOwnWindow(_ drop: ActionTarget) -> Bool {
        guard let start = drop.dragStart, let window = drop.window, start.window == window, start.app == drop.app,
              frameRoles.contains(start.role), !start.frame.isNull, start.frame.contains(start.point) else { return false }
        let p = start.point, f = start.frame
        let inTitleBar = p.y - f.minY <= 40
        let onEdge = p.x - f.minX <= 8 || f.maxX - p.x <= 8 || f.maxY - p.y <= 8
        return inTitleBar || onEdge || start.role == "AXSplitter"
    }

    static func isPaste(_ names: [String]) -> Bool {
        names.contains { $0.trimmingCharacters(in: .whitespaces).range(of: pasteWord, options: [.regularExpression, .caseInsensitive]) != nil }
    }

    /// Context menus and buttons often show no shortcut, so the name is all there is to go by.
    private static let pasteWord = #"^((paste|einsetzen|einfügen|coller|pegar|incolla|colar|вставить|plakken|wklej|yapıştır|tempel|dán|klistra in|لصق)\b|粘贴|粘貼|貼上|貼り付け|ペースト|붙여넣기|पेस्ट|चिपका)"#

    static func verdict(_ text: String, on target: ActionTarget?) -> Verdict {
        if target?.isPassword == true { return .deny(passwordRefusal) }
        let codeApp = runsCode(target?.app ?? "")
        // Code points, not characters: thousands of combining marks make one character, and every code point is scanned.
        if codeApp, text.unicodeScalars.count > maxInCodeApp {
            return .deny("That is more than \(maxInCodeApp) characters, too much to check in an app that can run what is typed. Type a shorter piece.")
        }
        if isDangerousShell(text) { return .deny(shellRefusal) }
        guard codeApp else { return .allow }
        if hasHiddenCharacter(target?.app == chatGPT ? text.replacingOccurrences(of: "\n", with: " ") : text) {
            return .deny("Line breaks and hidden characters are not typed into an app that can run what is typed. Type one plain line at a time.")
        }
        return .confirm("Type this into an app that can run it? “\(text)”")
    }
}

/// Windows macOS itself puts up to ask for a password, a fingerprint or a permission.
enum SystemPrompt {
    static let refusal = "This is a macOS security question. Only the user may answer it. Ask them to, then call look."
    /// These take the keyboard wherever the front app is. A permission box does not until it is clicked, so it is left out:
    /// one that nobody answered would otherwise stop all typing.
    private static let password: Set<String> = ["com.apple.SecurityAgent", "com.apple.LocalAuthentication.UIAgent"]
    private static let apps = password.union(["com.apple.UserNotificationCenter"])

    static func isOne(_ bundle: String) -> Bool { apps.contains(bundle) }

    static let bundle: (pid_t) -> String? = { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier }

    /// The prompt under a point (global, top-left origin); nil also when the windows cannot be read.
    static func app(at point: CGPoint, in windows: NeverTouch.Windows? = NeverTouch.windows(), bundle: (pid_t) -> String? = bundle) -> String? {
        NeverTouch.owners(at: point, in: windows ?? []).lazy.compactMap(bundle).first(where: isOne)
    }

    static func takesKeys(in windows: NeverTouch.Windows? = NeverTouch.windows(), bundle: (pid_t) -> String? = bundle) -> Bool {
        let shown = (windows ?? []).filter { ($0[kCGWindowAlpha as String] as? Double ?? 1) > 0 && $0[kCGWindowLayer as String] as? Int ?? 0 > 0 }
        return Set(shown.compactMap { $0[kCGWindowOwnerPID as String] as? pid_t }).contains { bundle($0).map(password.contains) == true }
    }
}

/// The Dock and Window Server keep windows as large as the screen above all others, and clicks go through them.
enum PassThroughWindow {
    /// By process, since macOS names the Dock in the user's language ("程序坞"). The names cover a process it says nothing about.
    static func isOne(owner pid: pid_t?, name: String, bundle: (pid_t) -> String? = SystemPrompt.bundle) -> Bool {
        name == "Dock" || name == "Window Server" || pid.flatMap(bundle) == "com.apple.dock"
    }

    /// True when the topmost visible non-pass-through window at `point` belongs to Glide (`selfPID`).
    static func isGlideWindow(at point: CGPoint,
                              in windows: NeverTouch.Windows,
                              selfPID: pid_t = getpid(),
                              passThroughNumbers: Set<Int> = [],
                              bundle: (pid_t) -> String? = SystemPrompt.bundle) -> Bool {
        for info in windows {
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict), bounds.contains(point),
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0
            else { continue }
            if isOne(owner: pid, name: info[kCGWindowOwnerName as String] as? String ?? "", bundle: bundle) { continue }
            if pid == selfPID, let number = info[kCGWindowNumber as String] as? Int, passThroughNumbers.contains(number) {
                continue
            }
            return pid == selfPID
        }
        return false
    }
}

/// Checks each step before it runs, whatever the model decided about calling `confirm`.
final class SafetyGate {
    /// Where the control is that a confirmation asks about, in global screen points with a top-left origin. Set only
    /// while the question is put to the user, for whoever draws it.
    @TaskLocal static var askingAbout: CGRect?

    private static let takeoverGrace: TimeInterval = 1.5

    private let probe: (Action) async -> ActionTarget?
    private let askBeforeSending: () -> Bool
    private let ultraFree: () -> Bool
    private let unrestricted: () -> Bool
    private let now: () -> Date
    /// The plain text a paste would put in, or nil when there is none or it cannot be read in time.
    private let pasteboard: () async -> String?
    private let lock = NSLock()
    private var allowed: Set<Risk> = []
    private var typingApproved: Set<String> = []
    /// Sites the user said yes to during this task.
    private var approvedHosts: Set<String> = []
    /// The model's own approved `confirm`: when it was given, and how many `act` batches had started by then.
    private var approval: (at: Date, acts: Int, words: Set<String>, pays: Bool)?
    private var actsStarted = 0
    private var halted = false
    private var actsRunning = 0
    private var lastAct: Date?
    private var questionsOpen = 0
    private var request = ""
    private var sendForbidden = false
    private var deleteForbidden = false
    /// What the last request that forbade something itself did not allow, and when it was given or its task ended. One that
    /// only inherits it does not count, or it would never run out.
    private var ban: (risks: [Risk], request: String, at: Date)?
    private var forbidsItself = false
    /// What Glide asked at the end of the last task, until the next request.
    private var question: (text: String, at: Date)?
    private static let followUpWithin: TimeInterval = 600
    private var overheard = false
    /// The request itself was overheard, not only words that joined it. Unrestricted is off for all of it.
    private var startedOverheard = false
    /// What the user's own words asked for in this task; unlike `allowed`, not used up.
    private var ownRisks: Set<Risk> = []
    /// Overheard words joined the user's own request, and what they asked for.
    private var overheardJoined = false
    private var overheardRisks: Set<Risk> = []
    /// The user's own words ask for something to be paid, and the sites or apps that yes went to. Only Unrestricted goes by these.
    private var paymentAsked = false
    private var paidAt: Set<String> = []
    /// The checkout the last payment step went to, how many steps of it were let through, and when the last one was.
    private var checkout: (payee: String, steps: Int, at: Date)?
    private static let checkoutSteps = 2
    private static let checkoutWithin: TimeInterval = 300
    /// Questions in a row that nobody answered, in Unrestricted.
    private var unanswered = 0
    /// The text a send would put out, while it is known for certain: one type step and nothing since that could change it.
    private enum Typed {
        case one(app: String, text: String)
        case several
    }
    private var typed: Typed?
    /// App, button and text of what was sent or posted in this task.
    private var sent: Set<[String]> = []
    /// What each code app's current line holds, by bundle id.
    private var lines: [String: String] = [:]
    /// The same as it was last checked, with its question. Backspace and Tab can change it after that.
    private var checkedLines: [String: String] = [:]
    /// The lines each terminal has run in this task, in Unrestricted.
    private var ran: [String: String] = [:]
    /// The terminals whose oldest lines are no longer in `ran`.
    private var lostStart: Set<String> = []
    /// The terminal the last steps typed into, and the lines they gave it. Any other step in between could have ended or
    /// left the text those lines belong to, so it starts afresh.
    private var typedOn: (app: String, lines: String)?
    /// What `run_command` was let through with in this task, each in brackets of its own: a file one saved, the next can run.
    private var commandsRun: [(text: String, left: CommandFloor.Left)] = []
    /// Names of what the commands let go from `commandsRun` and `ran` saved. Starting one is asked about once.
    private var forgottenFiles: Set<String> = []
    private let secureInput: () -> Bool
    private let systemPrompt: () -> Bool
    /// The name people know the app of a bundle id by, for the question. Nil leaves the app out.
    private let appName: (String) -> String?
    /// True only on the terminal agent gate: refuses acting in code-running apps and opening programs/scripts.
    private let blocksCodeApps: Bool
    /// The user cannot see the screen the task works on: whatever sends, posts, pays or deletes needs their yes, also when
    /// their request or their safety settings would cover it.
    private let asksAlways: () -> Bool
    private let frontmost: () async -> String?

    var isOutsideMode: Bool { blocksCodeApps }

    func isCodeAppInFront() async -> Bool {
        guard blocksCodeApps else { return false }
        return TypedRules.runsCode(await frontmost() ?? "")
    }

    static let runningAppName: (String) -> String? = { NSRunningApplication.runningApplications(withBundleIdentifier: $0).first?.localizedName }

    init(probe: @escaping (Action) async -> ActionTarget? = { _ in nil },
         askBeforeSending: @escaping () -> Bool = { Prefs.askBeforeSending },
         ultraFree: @escaping () -> Bool = { Prefs.ultraFree },
         unrestricted: @escaping () -> Bool = { Prefs.unrestricted },
         now: @escaping () -> Date = Date.init,
         pasteboard: @escaping () async -> String? = { await SafetyGate.pastedText() },
         secureInput: @escaping () -> Bool = { IsSecureEventInputEnabled() },
         systemPrompt: @escaping () -> Bool = { SystemPrompt.takesKeys() },
         appName: @escaping (String) -> String? = { _ in nil },
         blocksCodeApps: Bool = false,
         asksAlways: @escaping () -> Bool = { false },
         frontmost: @escaping () async -> String? = { nil }) {
        self.appName = appName
        self.secureInput = secureInput
        self.systemPrompt = systemPrompt
        self.probe = probe
        // A terminal agent's gate stays strict whatever the user's safety settings say, except in Unrestricted.
        self.askBeforeSending = blocksCodeApps ? { true } : { askBeforeSending() || asksAlways() }
        self.ultraFree = blocksCodeApps ? { false } : { ultraFree() && !asksAlways() }
        self.unrestricted = { unrestricted() && !asksAlways() }
        self.asksAlways = asksAlways
        self.now = now
        self.pasteboard = pasteboard
        self.blocksCodeApps = blocksCodeApps
        self.frontmost = frontmost
    }

    /// Another app can promise the pasteboard's text and be slow to hand it over, so the read is not waited on past a second.
    static func pastedText(timeout: Double = 1) async -> String? {
        let once = Once()
        // Dispatch, not tasks: a read that never returns must not hold a cooperative thread the timeout needs.
        return await withCheckedContinuation { c in
            DispatchQueue.global().async {
                let text = NSPasteboard.general.string(forType: .string)
                once.run { c.resume(returning: text) }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { once.run { c.resume(returning: nil) } }
        }
    }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func run(_ f: () -> Void) {
            let first = lock.withLock { () -> Bool in
                defer { done = true }
                return !done
            }
            if first { f() }
        }
    }

    /// True while a touch from the user should stop the task: during an `act` and just after it, so they can
    /// use the Mac while Glide thinks. Not while a confirmation waits for their click.
    var interruptible: Bool {
        lock.withLock {
            guard questionsOpen == 0, !halted else { return false }
            if actsRunning > 0 { return true }
            guard let lastAct else { return false }
            return now().timeIntervalSince(lastAct) < Self.takeoverGrace
        }
    }

    func acting<T>(_ body: () async throws -> T) async rethrows -> T {
        let number = lock.withLock { () -> Int in
            actsRunning += 1
            actsStarted += 1
            return actsStarted
        }
        defer {
            lock.withLock {
                actsRunning -= 1
                lastAct = now()
                if let approval, number > approval.acts { self.approval = nil }
            }
        }
        do { return try await body() } catch {
            // The step that failed may have been the typing.
            lock.withLock { typed = nil }
            throw error
        }
    }

    /// `joining`: the words add to a running task, which stays overheard, or told not to send, if it was.
    /// `keeping`: what a new task may not do although its own words don't say so, because an earlier request it goes on from did.
    /// `answering`: the user answers what Glide just asked, see `isAnswer`. The request before goes on, with what it allowed and has not used.
    /// `firmly`: what an open plan forbade that these words share only a word with. Their own "send" does not lift it.
    func begin(request: String, joining: Bool = false, keeping held: [Risk] = [], firmly firm: [Risk] = [], answering: Bool = false) {
        let joining = joining || answering
        // An outside agent's words never grant permissions, even if a caller passes them here.
        let request = blocksCodeApps ? "" : request
        // Scanned once: on a very long prompt each scan takes a noticeable moment.
        let forbids = RiskRules.forbidsSending(request), forbidsDelete = RiskRules.forbidsAnyDelete(request)
        let forbidsSend = RiskRules.forbidsAnySend(request)
        let grants = RiskRules.granted(by: request, askBeforeSending: askBeforeSending(), forbidden: forbids)
        let overheardPrefix = "(heard hands-free)"
        let heard = request.hasPrefix(overheardPrefix)
        // "The first one" limits a request, and is an answer.
        let keepsEarlier = joining && !forbids && !heard && (answering || !RiskRules.limits(request))
        let wantsToPay = RiskRules.wantsToPay(request)
        let named = RiskRules.granted(by: heard ? String(request.dropFirst(overheardPrefix.count)) : request, askBeforeSending: false)
        // "Ask before sending" may still be stored under Unrestricted, where it asks nothing.
        let lifts = unrestricted()
        lock.withLock {
            if !joining {
                startedOverheard = heard
                overheardJoined = false
                overheardRisks = []
                paymentAsked = false
                paidAt = []
            }
            if wantsToPay == false || answering && !paidAt.isEmpty {
                paymentAsked = false
                paidAt = []
            }
            if heard {
                // Overheard words can only hold back: what they ask for is asked about.
                overheardJoined = joining
                overheardRisks.formUnion(named)
                if wantsToPay == true { overheardRisks.insert(.pay) }
            } else {
                ownRisks = joining ? ownRisks.union(named) : named
                overheardRisks.subtract(named)
                if wantsToPay == true {
                    paymentAsked = true
                    paidAt = []
                    overheardRisks.remove(.pay)
                }
                unanswered = 0
            }
            if keepsEarlier {
                allowed.formUnion(grants)
            } else {
                allowed = grants
                typingApproved = []
            }
            if !joining {
                approvedHosts = []
                typed = nil
                typedOn = nil
                sent = []
                lines = [:]
                checkedLines = [:]
                ran = [:]
                lostStart = []
                commandsRun = []
                forgottenFiles = []
            }
            // Overheard words never join the user's own: what they name would then count as said by the user.
            if !joining || self.request.hasPrefix(overheardPrefix) {
                self.request = request
            } else if !heard, !self.request.hasSuffix("; " + request) {
                // An answer begins twice, before a shortcut is tried and again for the model.
                self.request += "; " + request
            }
            overheard = heard || (joining && overheard)
            let again = lifts ? named : grants
            let allowsAgain = !heard && (again.contains(.send) || again.contains(.post))
            let allowsDeleteAgain = !heard && named.contains(.delete)
            // The open plan can forbid more than the request the answer belongs to.
            let kept = answering ? held + forbiddenNow : joining ? forbiddenNow : held
            sendForbidden = forbidsSend || firm.contains(.send) || kept.contains(.send) && !allowsAgain
            deleteForbidden = forbidsDelete || firm.contains(.delete) || kept.contains(.delete) && !allowsDeleteAgain
            if sendForbidden { allowed.subtract([.send, .post]) }
            if deleteForbidden { allowed.remove(.delete) }
            approval = nil
            halted = false
            question = nil
            forbidsItself = forbidsSend || forbidsDelete || joining && forbidsItself
            if forbidsItself {
                ban = (forbiddenNow, self.request, now())
            } else if joining || !held.isEmpty {
                ban?.risks.removeAll { $0 == .delete ? allowsDeleteAgain : allowsAgain }
            }
        }
    }

    /// What the running task was told not to do. A list and not a set, so that it is saved the same way every time.
    var forbidden: [Risk] { lock.withLock { forbiddenNow } }

    /// Runs under the lock.
    private var forbiddenNow: [Risk] { (sendForbidden ? [.send] : []) + (deleteForbidden ? [.delete] : []) }

    /// What still holds for a request that comes soon after: "make it shorter" is about the mail that must not be sent,
    /// "open Spotify" is not.
    func forbiddenLately(for text: String) -> [Risk] {
        let (ban, asked) = lock.withLock { (self.ban, self.question != nil) }
        guard let ban, now().timeIntervalSince(ban.at) < Self.followUpWithin,
              PlanWords.followsUp(text, after: ban.request) || asked && !PlanWords.startsAnew(text) else { return [] }
        return ban.risks
    }

    /// The task ended with this question to the user.
    func asked(_ text: String) { lock.withLock { question = (text, now()) } }

    /// Whether `text` answers what Glide just asked. Only for words the user said to Glide or typed themselves.
    func isAnswer(_ text: String) -> Bool {
        guard let question = lock.withLock({ question }), now().timeIntervalSince(question.at) < Self.followUpWithin else { return false }
        return PlanWords.answers(text, to: question.text)
    }

    /// A new chat has nothing to do with the last request.
    func newChat() {
        lock.withLock {
            ban = nil
            question = nil
        }
    }

    func end() {
        lock.withLock {
            lastAct = nil
            if forbidsItself { ban?.at = now() }
        }
    }

    func halt() { lock.withLock { halted = true } }
    /// Stop reaches the gate before it reaches a call that is about to act.
    var isHalted: Bool { lock.withLock { halted } }

    /// For one step of a request whose rest was dealt with earlier: what the request forbids still holds, and what it
    /// allowed is asked about again, so nothing is sent, paid or deleted twice on its words.
    func revokeGrants() {
        lock.withLock {
            allowed = []
            ownRisks = []
            paymentAsked = false
        }
    }

    /// The task is given to the AI again after something may have been paid: another payment is asked about.
    func forgetPayment() {
        lock.withLock {
            paymentAsked = false
            paidAt = []
        }
    }

    func asking<T>(_ body: () async -> T) async -> T {
        lock.withLock { questionsOpen += 1 }
        defer { lock.withLock { questionsOpen -= 1 } }
        return await body()
    }

    /// `summary`: what the model's approved confirm said. Its words decide which risky step the yes covers.
    func userApproved(_ summary: String = "") {
        // "Confirm the order for $40" asks for a payment in no order of its own. A word of paying alone does not.
        let words = Self.words(summary)
        let pays = RiskRules.wantsToPay(summary) == true || RiskRules.namesPrice(summary) && !words.isDisjoint(with: Risk.pay.words)
        lock.withLock { approval = (now(), actsStarted, words, pays) }
    }

    private static let approvalLifetime: TimeInterval = 60
    private static let stopWords: Set<String> = [
        "a", "an", "the", "it", "this", "that", "these", "those", "to", "for", "of", "and", "or", "in", "on", "at", "by", "with",
        "from", "my", "your", "me", "i", "you", "now", "yes", "ok", "okay", "please", "all", "button", "click", "press", "go", "ahead",
    ]

    static func words(_ text: String) -> Set<String> {
        Set(text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)).subtracting(stopWords)
    }

    /// `names`: the label of the control the risky step lands on.
    private func spend(_ risk: Risk, names: [String]) -> Bool {
        let label = names.reduce(into: risk.words) { $0.formUnion(Self.words($1)) }
        // Asking before sending may have been switched on since the request was given.
        let mustAsk = (risk == .send || risk == .post) && askBeforeSending() || asksAlways()
        return lock.withLock {
            // Paying always asks for itself: a yes about something else must not pay. The model's yes lasts only until the
            // next `act` batch ends or a minute passes, and covers only a step its summary named, by kind or by label.
            // shortcut: a label word shared with the summary ("Delete email" after "Email Bob") still counts; upgrade to matching the summary's verb.
            if let approval, risk != .pay, !approval.words.isDisjoint(with: label) {
                self.approval = nil
                if now().timeIntervalSince(approval.at) < Self.approvalLifetime { return true }
            }
            return !mustAsk && allowed.remove(risk) != nil
        }
    }

    /// Whether files may go to the Trash without asking, by the same rule as a click on Delete. Uses up the request's one delete.
    func allowsDelete() throws -> Bool {
        if lock.withLock({ halted }) { throw CancellationError() }
        return (asksNothing && !lock.withLock { overheardJoined || deleteForbidden }) || spend(.delete, names: [])
    }

    var deletesForbidden: Bool { lock.withLock { deleteForbidden } }

    var isOverheard: Bool { lock.withLock { overheard } }

    /// Unrestricted mode, unless the request was only overheard. Words overheard later do not end it: what they ask for
    /// is judged on its own.
    var asksNothing: Bool {
        unrestricted() && lock.withLock { !startedOverheard }
    }

    /// Whether the model may run commands, with `run_command` or typed into a terminal: only on the user's own words. A
    /// terminal agent has a shell of its own.
    private var runsCommands: Bool { !blocksCodeApps && asksNothing && !lock.withLock { overheardJoined } }

    /// Unrestricted mode, also for a request that began overheard: whether commands are offered at all. The tool list must
    /// not change between two requests.
    var offersCommands: Bool { !blocksCodeApps && unrestricted() }

    /// The model's own `confirm` is put to the user only for what Unrestricted still asks about. A yes given this way
    /// must not go to `userApproved`: nobody gave it.
    func approvesItself(_ summary: String) -> Bool {
        let words = Self.words(summary), sends = !words.isDisjoint(with: Risk.send.words.union(Risk.post.words))
        let deletes = !words.isDisjoint(with: Risk.delete.words)
        let pays = !words.isDisjoint(with: Risk.pay.words) || RiskRules.namesPrice(summary) || RiskRules.wantsToPay(summary) == true
        guard asksNothing, !Unattended.endsSession(summary) else { return false }
        return lock.withLock { !overheardJoined && (paymentAsked || !pays) && !(sends && sendForbidden) && !(deletes && deleteForbidden) }
    }

    /// `label`: what Glide itself read on the control being clicked (an element list entry or OCR text). It counts
    /// as a button label when Accessibility finds nothing risky at that point, which it cannot in canvas and OCR-only apps.
    /// `userAsked`: a key from the user's own spoken command, not from the model. Returns the risk when a risky step was let through.
    @discardableResult
    func check(_ action: Action, label: String? = nil, userAsked: Bool = false, ask: (String) async -> ConfirmAnswer) async throws -> Risk? {
        if lock.withLock({ halted }) { throw CancellationError() }
        if !TypedRules.goesOnTyping(action) { lock.withLock { typedOn = nil } }
        let said = userAsked && !isOverheard
        let unattended = asksNothing
        if !said, case .key(let combo, _) = action, TypedRules.endsSession(combo), !(unattended && TypedRules.logsOut(combo)) {
            throw GlideError(unattended ? Self.sessionSkip : TypedRules.sessionRefusal)
        }
        if case let .drag(x, y, toX, toY) = action {
            return try await checkDrag(action, from: CGPoint(x: x, y: y), to: CGPoint(x: toX, y: toY), label: label, ask: ask)
        }
        if unattended { return try await checkUnattended(action, label: label, said: said, ask: ask) }
        let probed: ActionTarget?
        switch action {
        case .click, .key:
            probed = await probe(action)
            try await refuseOutside(action, on: probed)
            if !said { try refuseHandsOff(action, on: probed) }
            if TypedRules.runsCode(probed?.app ?? "") {
                try await checkInCodeApp(action, label: label, said: said, probed: probed, ask: ask)
            }
        case let .open(address, app):
            lock.withLock { typed = nil }
            try await refuseOutside(action, on: nil)
            // A terminal or editor given a file can run it, whatever the file is called.
            if WebAddress.runsProgram(action) || app.map(TypedRules.namedAppRunsCode) == true {
                try await confirmed(Self.openQuestion(address, app), because: AskReason.runsProgram, action, probed: nil, ask: ask)
                return nil
            }
            try await checkAddress(address, action, probed: nil, ask: ask)
            return nil
        case let .type(text):
            let found = await probe(action)
            let app = found?.app ?? ""
            if found?.isPassword == true { ActionLog.shared.typedInPasswordField(text) }
            try await refuseOutside(action, on: found)
            if !said { try refuseHandsOff(action, on: found) }
            if let risk = RiskRules.risk(of: action, on: found) {
                throw GlideError("a button that can \(risk.rawValue) has the focus, and typing would press it, so nothing was typed. Click a text field first.")
            }
            // A space or a return in the text presses the button that has the focus.
            if let danger = Unattended.danger(action, on: found, label: label) {
                try await confirmed(danger, because: AskReason.danger, action, probed: found, about: found?.frame.rect, ask: ask)
            }
            switch TypedRules.verdict(text, on: found) {
            case .allow:
                // Typed into the address bar, an address opens the same as with `open`.
                if RiskRules.isAddressBar(found), !WebAddress.isSearch(text) { try await checkAddress(text, action, probed: found, ask: ask) }
            case .deny(let why): throw GlideError(why)
            case .confirm(var question):
                // Judged with what is already on that line, or a command could arrive in pieces that each look harmless.
                let whole = lineSoFar(app) + text
                try refuseFloor(text, whole, in: app)
                if whole != text {
                    switch TypedRules.verdict(whole, on: found) {
                    case .confirm(let full): question = full
                    case .deny, .allow: throw GlideError(Self.wholeLineRefusal)
                    }
                }
                // Both, because joining hides a word that starts this piece: "ls" and "eval x" make "lseval x".
                let chains = app != TypedRules.chatGPT && (TypedRules.chainsCommands(text) || TypedRules.chainsCommands(whole) || deletesAnyway(whole))
                // One yes covers plain commands in that app for this request; chained or redirected ones are shown again.
                if chains || !ultraFree() && !lock.withLock({ typingApproved.contains(app) }) {
                    try await confirmed(question, because: AskReason.typing, action, probed: found, ask: ask)
                    lock.withLock { _ = typingApproved.insert(app) }
                }
                add(text, toLineOf: app)
            }
            lock.withLock { typed = typed == nil ? .one(app: app, text: text) : .several }
            return nil
        default: return nil
        }
        // Backspace may have made another command of the line since it was typed.
        if case .key(let combo, _) = action, TypedRules.runsLine(combo) { try refuseFloor(lineSoFar(probed?.app ?? ""), in: probed?.app ?? "") }
        // Whatever happens below, the text typed before this step is only still certain if this step sends it.
        let before = lock.withLock { () -> Typed? in
            defer { typed = Self.typed(typed, after: action) }
            return typed
        }
        let app = probed?.app ?? ""
        if let danger = Unattended.danger(action, on: probed, label: label) {
            try await confirmed(danger, because: AskReason.danger, action, probed: probed, about: probed?.frame.rect, ask: ask)
        }
        // Finder runs a script or an installer that is opened, the same as the open step.
        if app == "com.apple.finder", Self.opensInFinder(action), let program = probed?.names.first(where: { WebAddress.runsProgram($0) }) {
            try await confirmed(Self.openQuestion(program, nil), because: AskReason.runsProgram, action, probed: probed, ask: ask)
            passed(action, in: app, risk: nil)
            return nil
        }
        var target = probed
        if let label, RiskRules.risk(of: action, on: probed) == nil {
            target = ActionTarget(app: probed?.app ?? "", role: probed?.role == "AXLink" ? "AXLink" : "AXButton", names: [label])
        }
        guard let risk = RiskRules.risk(of: action, on: target) else {
            passed(action, in: app, risk: nil)
            return nil
        }
        if case .key = action, let button = RiskRules.defaultButton(of: target, causing: risk) { target = button }
        if case let .key(_, times) = action, times > 1 {
            throw GlideError("a key that can \(risk.rawValue) must be pressed once per step")
        }
        var message: String?
        if risk == .send || risk == .post, case let .one(typedIn, text)? = before, !app.isEmpty, typedIn == app { message = text }
        let sending = message.map { [app, target?.names.first ?? "", $0.split(whereSeparator: \.isWhitespace).joined(separator: " ")] }
        let again = sending.map { key in lock.withLock { sent.contains(key) } } ?? false
        if !again {
            // Only the title or Glide's own reading: help and placeholder text is the page's to write.
            if spend(risk, names: Array(target?.names.prefix(1) ?? [])) {
                passed(action, in: app, risk: risk, sent: sending)
                return risk
            }
            if ultraFree(), risk == .send || risk == .post, !lock.withLock({ sendForbidden }) {
                passed(action, in: app, risk: risk, sent: sending)
                return risk
            }
        }
        let place = app.isEmpty ? nil : appName(app)
        // "Send this in Mail (“Send”)" says it twice.
        let button = target?.names.first { !$0.isEmpty }.flatMap { place != nil && risk.words.contains($0.lowercased()) ? nil : $0 }
        var question = risk.asked + (place.map { " in \($0)" } ?? "") + (button.map { " (“\(String($0.prefix(60)))”)" } ?? "") + "?"
        if again { question += " The same text may already have been sent in this task." }
        if RiskRules.dependsOnDialog(target), let dialog = target?.dialog { question += " The box says: “\(dialog.prefix(100))”" }
        if let message { question += " Last typed: “\(message.prefix(Self.maxQuoted))\(message.count > Self.maxQuoted ? "…” (cut)" : "”")" }
        let sends = risk == .send || risk == .post
        let why = again ? AskReason.again : risk == .pay ? AskReason.pay : sends && lock.withLock({ sendForbidden }) ? AskReason.heldBack
            : asksAlways() ? AskReason.unseen : sends && askBeforeSending() ? AskReason.careful : AskReason.uncovered(risk)
        try await confirmed(question, because: why, action, probed: probed, about: target?.frame.rect, ask: ask)
        passed(action, in: app, risk: risk, sent: sending)
        return risk
    }

    private static let maxQuoted = 600

    private static func opensInFinder(_ action: Action) -> Bool {
        switch action {
        case let .click(_, _, _, count, _): return count > 1
        case let .key(combo, _):
            // Parsed, because "command+o" and "cmd + o" press the same keys.
            guard let (code, flags) = try? Keys.parse(combo), flags.contains(.maskCommand) else { return false }
            return ["cmd+o", "cmd+down"].contains { (try? Keys.parse($0))?.0 == code }
        default: return false
        }
    }

    private static func openQuestion(_ address: String, _ app: String?) -> String {
        "Open “\(address.prefix(300))”" + (app.map { " with “\($0.prefix(300))”" } ?? "") + "?"
    }

    /// Called once `action` is let through; a refused Return leaves the line as it was.
    private func passed(_ action: Action, in app: String, risk: Risk?, sent key: [String]? = nil) {
        if case .key(let combo, _) = action, TypedRules.runsLine(combo) { runs(lineSoFar(app), in: app) }
        lock.withLock {
            if case let .key(combo, times) = action { lines[app] = lines[app].map { TypedRules.line($0, afterKey: combo, times: times) } }
            if risk != nil { typed = nil }
            if let key { sent.insert(key) }
        }
    }

    /// Told of every line a terminal is about to run, on whatever thread it was checked. Set once, before the first step.
    var ranInTerminal: (String) -> Void = { _ in }

    private func runs(_ line: String, in app: String) {
        guard TypedRules.isShell(app), line.contains(where: { !$0.isWhitespace }) else { return }
        ranInTerminal(line)
    }

    /// A click or Tab goes to another field, where typing starts afresh. Any other key may have changed the text.
    private static func typed(_ typed: Typed?, after action: Action) -> Typed? {
        guard typed != nil, case .key(let combo, _) = action, (try? Keys.parse(combo))?.0 != 48 else { return nil }
        return .several
    }

    /// Steps only the user may take themselves: answering macOS's own questions and typing a password.
    private func refuseHandsOff(_ action: Action, on target: ActionTarget?) throws {
        if SystemPrompt.isOne(target?.app ?? "") { throw GlideError(SystemPrompt.refusal) }
        let entersText: Bool
        switch action {
        case .type: entersText = true
        case .key(let combo, _): entersText = TypedRules.typesCharacter(combo) || TypedRules.isPaste(combo: combo)
        default: return
        }
        if systemPrompt() { throw GlideError(SystemPrompt.refusal) }
        guard entersText else { return }
        // An app too slow to say what is focused may be showing a password field, and macOS knows when one is.
        // Terminals can keep that switch on for themselves.
        let unread = target?.role.isEmpty != false && !TypedRules.runsCode(target?.app ?? "")
        if target?.isPassword == true || unread && secureInput() { throw GlideError(TypedRules.passwordRefusal) }
    }

    private static let click = 12.0

    private static let outsideScriptExtensions: Set<String> = [
        "py", "rb", "pl", "js", "mjs", "cjs", "ts", "zsh", "bash", "fish", "ksh", "csh", "dmg", "bin", "run", "jar",
    ]

    private static func outsideRunsProgram(_ address: String) -> Bool {
        if WebAddress.runsProgram(address) { return true }
        var path = (address.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
        if let url = URL(string: path), let scheme = url.scheme {
            guard scheme.lowercased() == "file" else { return false }
            path = url.path
        }
        let resolved = (path as NSString).resolvingSymlinksInPath
        if resolved != path, WebAddress.runsProgram(resolved) { return true }
        return outsideScriptExtensions.contains((resolved as NSString).pathExtension.lowercased())
    }

    static func outsideOpensGlide(_ address: String,
                                  app: String?,
                                  bundleID: String? = Bundle.main.bundleIdentifier,
                                  bundleURL: URL = Bundle.main.bundleURL,
                                  blocksOpening: (_ target: String, _ app: String?, _ list: [String: String]) -> Bool = { NeverTouch.blocksOpening($0, app: $1, in: $2) }) -> Bool {
        var list: [String: String] = ["dev.glide.app": "Glide"]
        let appURL = bundleURL.pathExtension == "app" ? bundleURL.resolvingSymlinksInPath() : nil
        let appName = appURL.map { $0.deletingPathExtension().lastPathComponent } ?? "Glide"
        if let bundleID, !bundleID.isEmpty, bundleID != "com.apple.dt.xctest.tool" {
            list[bundleID] = appName
        }
        if blocksOpening(address, app, list) { return true }
        let ids = Set(list.keys.map { $0.lowercased() })
        func matchesGlidePath(_ raw: String) -> Bool {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return false }
            if ids.contains(trimmed.lowercased()) { return true }
            var path = (trimmed as NSString).expandingTildeInPath
            if let url = URL(string: trimmed), url.isFileURL { path = url.path }
            guard path.hasPrefix("/") else { return false }
            let resolved = (path as NSString).resolvingSymlinksInPath
            if let appPath = appURL?.path, resolved == appPath || resolved.hasPrefix(appPath + "/") { return true }
            let lower = resolved.lowercased()
            if (resolved as NSString).lastPathComponent.lowercased() == "glide.app" || lower.contains("/glide.app/") { return true }
            if let found = Bundle(path: resolved)?.bundleIdentifier?.lowercased(), ids.contains(found) { return true }
            return false
        }
        if matchesGlidePath(address) { return true }
        if let app, matchesGlidePath(app) { return true }
        return false
    }

    /// What a terminal agent may not do in any mode.
    private func refuseOutside(_ action: Action, on target: ActionTarget?) async throws {
        guard blocksCodeApps else { return }
        switch action {
        case .click:
            // With no screen picture yet there is nothing to check the point against.
            guard let target else { throw GlideError("Call look first, then click.") }
            if target.isGlide { throw GlideError("Terminal agents cannot click inside Glide.") }
            try await refuseCodeApp(on: target)
        case .key, .type:
            try await refuseCodeApp(on: target)
        case let .open(address, app):
            if Self.outsideOpensGlide(address, app: app) { throw GlideError("Terminal agents cannot open Glide.") }
            if Self.outsideRunsProgram(address) || app.map(Self.outsideRunsProgram) == true { throw GlideError("Terminal agents cannot open scripts or executable files.") }
            if app.map(TypedRules.namedAppRunsCode) == true { throw GlideError("Terminal agents cannot open items in apps that run code.") }
        default: break
        }
    }

    private func refuseCodeApp(on target: ActionTarget?) async throws {
        let frontRunsCode = await isCodeAppInFront()
        if frontRunsCode || TypedRules.runsCode(target?.app ?? "") {
            throw GlideError("Terminal agents cannot act inside apps that run code. Opening and looking are allowed.")
        }
    }

    /// Pressing and letting go on the same button is a click, however far the pointer moved in between.
    /// `label`: what Glide itself read there, when it is the same at both ends.
    private func checkDrag(_ action: Action, from: CGPoint, to: CGPoint, label: String?, ask: (String) async -> ConfirmAnswer) async throws -> Risk? {
        if blocksCodeApps || !asksNothing {
            let drop = await probe(action)
            if blocksCodeApps {
                if drop?.isGlide == true || drop?.dragStart?.isGlide == true {
                    throw GlideError("Terminal agents cannot drag inside or into Glide.")
                }
                if await isCodeAppInFront() || TypedRules.runsCode(drop?.app ?? "") || TypedRules.runsCode(drop?.dragStart?.app ?? "") {
                    throw GlideError("Terminal agents cannot drag inside or into apps that run code.")
                }
            }
            if !asksNothing {
                lock.withLock { typed = nil }
                if let drop, TypedRules.runsCode(drop.app), !TypedRules.movesItsOwnWindow(drop) {
                    throw GlideError("Glide does not drop anything into an app that can run it. To move or resize a window, use the window step.")
                }
            }
        }
        let start = Action.click(x: from.x, y: from.y, button: "left", count: 1, modifiers: [])
        let end = Action.click(x: to.x, y: to.y, button: "left", count: 1, modifiers: [])
        if hypot(to.x - from.x, to.y - from.y) >= Self.click {
            let pressed = await probe(start), released = await probe(end)
            if blocksCodeApps {
                if pressed?.isGlide == true || released?.isGlide == true {
                    throw GlideError("Terminal agents cannot drag inside or into Glide.")
                }
                try await refuseCodeApp(on: pressed)
                try await refuseCodeApp(on: released)
            }
            if blocksCodeApps || !asksNothing {
                try refuseHandsOff(start, on: pressed)
                try refuseHandsOff(end, on: released)
            } else if pressed?.isGlide == true || released?.isGlide == true, !mentionsGlide {
                throw GlideError(Self.glideWindow)
            } else if let released, released.app != pressed?.app, TypedRules.isShell(released.app) {
                // The text of a dragged selection would land in the shell unread.
                throw GlideError("Glide does not drop anything into a terminal. Type the path or the text there instead.")
            }
            if released?.subrole == "AXTrashDockItem" { return try await check(end, label: "Move to Trash", ask: ask) }
            let isRead = label.map { RiskRules.risk(of: start, on: ActionTarget(role: "AXButton", names: [$0])) != nil } == true
            guard isRead || RiskRules.risk(of: start, on: pressed) != nil && released == pressed else { return nil }
        }
        return try await check(end, label: label, ask: ask)
    }

    private static let wholeLineRefusal = "Together with what is already typed on that line, this cannot be typed safely. Press return to run the line or ctrl+c to drop it, then type one plain line."

    /// No mode lets a command change Glide's own settings or files, whoever says yes.
    private func refuseFloor(_ pieces: String..., in app: String) throws {
        guard app != TypedRules.chatGPT, TypedRules.runsCode(app) else { return }
        for piece in Set(pieces) where !piece.isEmpty {
            if let why = CommandFloor.glidesOwn(piece) { throw GlideError(CommandFloor.message(why)) }
        }
    }

    private func lineSoFar(_ app: String) -> String {
        app == TypedRules.chatGPT ? "" : lock.withLock { lines[app] ?? "" }
    }

    private func add(_ text: String, toLineOf app: String) {
        guard app != TypedRules.chatGPT else { return }
        if text.contains(where: \.isNewline) { runs(lineSoFar(app) + text, in: app) }
        lock.withLock { lines[app, default: ""] += text }
    }

    /// Asks before an address the user did not say; one yes covers that site for the rest of the task.
    private func checkAddress(_ address: String, _ action: Action, probed: ActionTarget?, ask: (String) async -> ConfirmAnswer) async throws {
        let host = WebAddress.host(address)
        let (said, approved) = lock.withLock { (request, host.map { approvedHosts.contains($0) } ?? false) }
        guard !approved, WebAddress.needsConfirmation(address, request: said, ultraFree: ultraFree()) else { return }
        try await confirmed("Open “\(address.prefix(300))”?", because: AskReason.address, action, probed: probed, ask: ask)
        if let host { lock.withLock { _ = approvedHosts.insert(host) } }
    }

    /// The model's key that types a character is refused; one the user said passes, unless the speech was overheard.
    /// A paste is judged by the text it would put in, like typing.
    private func checkInCodeApp(_ action: Action, label: String?, said: Bool, probed: ActionTarget?, ask: (String) async -> ConfirmAnswer) async throws {
        switch action {
        case let .key(combo, _):
            if TypedRules.isPaste(combo: combo) { return try await checkPaste(action, said: said, probed: probed, ask: ask) }
            if case .deny(let why) = TypedRules.keyVerdict(combo, userAsked: said) { throw GlideError(why) }
        case .click:
            let names = (probed?.names ?? []) + (label.map { [$0] } ?? [])
            if probed?.pastes == true || TypedRules.isPaste(names) { try await checkPaste(action, said: said, probed: probed, ask: ask) }
        default:
            return
        }
    }

    /// Judged like typing: dangerous or hidden text is refused, text that can chain a second command asks every time, and
    /// plain text asks once per app, except in Relaxed or when the user said to paste. A pasteboard with no readable text asks.
    /// shortcut: the pasteboard is read at the check, so another app writing to it before the paste lands is not seen; upgrade to pasting checked text through Glide's own pasteboard write.
    private func checkPaste(_ action: Action, said: Bool, probed: ActionTarget?, ask: (String) async -> ConfirmAnswer) async throws {
        guard let text = await pasteboard(), !text.isEmpty else {
            return try await confirmed(TypedRules.pasteQuestion, because: AskReason.pasting, action, probed: probed, ask: ask)
        }
        if case .deny(let why) = TypedRules.verdict(text, on: probed) { throw GlideError(why) }
        let app = probed?.app ?? ""
        let whole = lineSoFar(app) + text
        if case .deny = TypedRules.verdict(whole, on: probed) { throw GlideError(Self.wholeLineRefusal) }
        try refuseFloor(text, whole, in: app)
        let covered = said || ultraFree() || app == TypedRules.chatGPT || lock.withLock { typingApproved.contains(app) }
        if !covered || TypedRules.chainsCommands(text) || TypedRules.chainsCommands(whole) || app != TypedRules.chatGPT && deletesAnyway(whole) {
            try await confirmed(TypedRules.pasteQuestion(text), because: AskReason.pasting, action, probed: probed, ask: ask)
            guard await pasteboard() == text else {
                throw GlideError("What would be pasted changed while waiting for the user's answer, so it was not pasted. Look again.")
            }
            lock.withLock { _ = typingApproved.insert(app) }
        }
        add(text, toLineOf: app)
    }

    /// The line changes files although the request says not to delete, so an earlier yes does not cover it.
    private func deletesAnyway(_ line: String) -> Bool { deletesForbidden && CommandFloor.changesFiles(line) }

    /// One user answer for a step the user's words did not cover. The model's own approved confirm is spent only by a
    /// click or key risk (`spend`): typing and addresses always get their own question, with the text shown.
    private func confirmed(_ question: String, because why: String, _ action: Action, probed: ActionTarget?, about frame: CGRect? = nil, ask: (String) async -> ConfirmAnswer) async throws {
        let answer = await AskReason.$current.withValue(AskReason.line(why, overheard: isOverheard, outside: blocksCodeApps)) {
            await Self.$askingAbout.withValue(frame) { await asking { await ask(ConfirmText.clean(question)) } }
        }
        try Task.checkCancellation()
        if lock.withLock({ halted }) { throw CancellationError() }
        guard answer == .yes else { throw GlideError(answer.refusal) }
        guard await probe(action) == probed else { throw GlideError(Self.screenChanged) }
    }

    private static let screenChanged = "the screen changed while waiting for the user's answer, so the step did not run. Look again."

    // MARK: Unrestricted

    private static let sessionSkip = "That key locks the Mac or force-quits apps, which would stop the work, so it is never pressed. Carry on without it."
    private static let glideFiles = "Those are Glide's own settings, logs or files, which keep the user safe, so they were not opened. For a saved task use the saved_tasks tool, if you have it. Otherwise carry on without them."
    private static let glideWindow = "That is Glide's own window. Its settings keep the user safe, and the user did not ask for Glide to be changed. Carry on without it."
    private static let overheardCommand = "Words Glide only overheard joined this task, so it runs no commands and types nothing into apps that can run them until the user gives a new request. Do this another way on screen, or skip it."
    private static let glideBundle = "dev.glide.app"

    /// The user's own words name Glide, so a click in its windows can be what they want.
    private var mentionsGlide: Bool {
        lock.withLock { request }.range(of: #"\bglide\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Text and the keys that press or change what has the focus, not the ones that go to another app.
    private static func presses(_ action: Action) -> Bool {
        guard case .key(let combo, _) = action else { return true }
        return FocusProbe.isReturn(action) || TypedRules.typesCharacter(combo)
    }

    /// Nothing is asked but a payment the user did not ask for, a send they said to hold back, the end of the session, erasing
    /// the Mac, and what words Glide only overheard may have asked for. The floor under commands holds whoever asked.
    private func checkUnattended(_ action: Action, label: String?, said: Bool, ask: (String) async -> ConfirmAnswer) async throws -> Risk? {
        if case let .open(address, app) = action {
            try await refuseOutside(action, on: nil)
            if CommandFloor.isGlidesFile(address) { throw GlideError(Self.glideFiles) }
            // A terminal given a file runs it, whatever the file is called.
            if WebAddress.runsProgram(action) || app.map(TypedRules.isShell) == true && address.contains("/") && !WebAddress.isFolder(address) {
                try await askOrSkip(Self.openQuestion(address, app), because: AskReason.runsOtherProgram, ask: ask) { true }
            }
            return nil
        }
        switch action {
        case .click, .key, .type: break
        default: return nil
        }
        let probed = await probe(action)
        try await refuseOutside(action, on: probed)
        if blocksCodeApps { try refuseHandsOff(action, on: probed) }
        let app = probed?.app ?? ""
        if probed?.isGlide == true || app == Self.glideBundle && Self.presses(action), !said, !mentionsGlide { throw GlideError(Self.glideWindow) }
        if app != TypedRules.chatGPT, app.isEmpty || TypedRules.runsCode(app) {
            try await checkCommandText(action, label: label, said: said, probed: probed, ask: ask)
        }
        if let danger = Unattended.danger(action, on: probed, label: label) {
            let name = label ?? probed?.names.first { !$0.isEmpty } ?? ""
            try await askOrSkip(danger + (name.isEmpty ? "" : " (“\(name.prefix(60))”)"), because: AskReason.danger, about: probed?.frame.rect, ask: ask) {
                await self.probe(action) == probed
            }
        }
        var target = probed
        if let label, RiskRules.risk(of: action, on: probed) == nil {
            var read = ActionTarget(app: app, role: "AXButton", names: [label], site: probed?.site ?? "")
            if read.site.isEmpty, RiskRules.risk(of: action, on: read) == .pay {
                read.site = await AXProbe.$paysHere.withValue(true) { await probe(action) }?.site ?? ""
            }
            target = read
        }
        guard let risk = RiskRules.risk(of: action, on: target) else {
            passed(action, in: app, risk: nil)
            return nil
        }
        if case .key = action, let button = RiskRules.defaultButton(of: target, causing: risk) { target = button }
        if case let .key(_, times) = action, times > 1 {
            throw GlideError("a key that can \(risk.rawValue) must be pressed once per step")
        }
        // A browser whose page could not be read is every shop at once, so it names no payee.
        let payee = target?.site.isEmpty == false ? target?.site ?? "" : TabbedApps.isBrowser(app) ? "" : app
        if let why = needsAnswer(risk, payee: payee, sendsMoney: risk == .pay && RiskRules.sendsMoney(target)) {
            if case .type = action {
                throw GlideError("a button that can \(risk.rawValue) has the focus, and typing would press it, so nothing was typed. Click a text field first.")
            }
            let button = target?.names.first { !$0.isEmpty }.map { " (“\($0.prefix(60))”)" } ?? ""
            let place = target?.site.isEmpty == false ? " on \(payee)" : app.isEmpty ? "" : appName(app).map { " in \($0)" } ?? ""
            try await askOrSkip("\(risk.asked)\(place)\(button)?", because: why, about: target?.frame.rect, ask: ask) { await self.probe(action) == probed }
            if risk == .pay { lock.withLock { paid(payee) } }
        }
        passed(action, in: app, risk: risk)
        return risk
    }

    /// Whether a payment step at `payee` belongs to the checkout just paid at: "Continue to payment", then "Pay now", soon
    /// after one another. Anything later or further is another payment. Runs under the lock.
    private func isSameCheckout(_ payee: String) -> Bool {
        guard !payee.isEmpty, paidAt.contains(payee), let checkout, checkout.payee == payee else { return false }
        return checkout.steps < Self.checkoutSteps && now().timeIntervalSince(checkout.at) < Self.checkoutWithin
    }

    /// Runs under the lock.
    private func paid(_ payee: String) {
        let goesOn = isSameCheckout(payee)
        paidAt.insert(payee)
        checkout = (payee, goesOn ? (checkout?.steps ?? 0) + 1 : 1, now())
    }

    private static let toldNotToSend = "You said not to send it yet."
    static let toldNotToDelete = "You said not to delete anything."

    /// Why the step needs the user's yes, or nil when their own words, or the yes to a `confirm` that named it just
    /// before, cover it.
    private func needsAnswer(_ risk: Risk, payee: String, sendsMoney: Bool) -> String? {
        lock.withLock {
            let why: String
            if sendForbidden, risk == .send || risk == .post || sendsMoney {
                why = Self.toldNotToSend
            } else if deleteForbidden, risk == .delete {
                why = Self.toldNotToDelete
            } else if risk == .pay {
                // The request covers one shop. A checkout that ends up somewhere else is asked about again.
                let covered = isSameCheckout(payee) || paymentAsked && paidAt.isEmpty
                if covered, !blocksCodeApps, !overheardRisks.contains(.pay) {
                    paid(payee)
                    return nil
                }
                why = blocksCodeApps ? "Glide cannot see whether you asked for this." : paidAt.isEmpty ? "You did not ask for this." : "This is not where you paid before."
            } else if overheardJoined, overheardRisks.contains(risk) || !ownRisks.contains(risk) {
                why = "Glide only overheard this."
            } else {
                return nil
            }
            // "Send the order status" has a word of paying in it and asks for none.
            guard let approval, risk == .pay ? approval.pays : !approval.words.isDisjoint(with: risk.words) else { return why }
            self.approval = nil
            guard now().timeIntervalSince(approval.at) < Self.approvalLifetime else { return why }
            if risk == .pay { paid(payee) }
            return nil
        }
    }

    /// Text on its way into an app that can run it, together with what is already on that line.
    private func checkCommandText(_ action: Action, label: String?, said: Bool, probed: ActionTarget?, ask: (String) async -> ConfirmAnswer) async throws {
        let app = probed?.app ?? "", isShell = TypedRules.isShell(app)
        let paste: Bool
        switch action {
        case .type: paste = false
        case .key(let combo, _): paste = TypedRules.isPaste(combo: combo)
        case .click: paste = probed?.pastes == true || TypedRules.isPaste((probed?.names ?? []) + (label.map { [$0] } ?? []))
        default: return
        }
        if case .key(let combo, let times) = action, !paste {
            guard !app.isEmpty else { return }
            // One by one the letters of a command would pass unread.
            if case .deny(let why) = TypedRules.keyVerdict(combo, userAsked: said) { throw GlideError(why) }
            if isShell { try await checkShellKey(combo, times: times, app: app, ask: ask) { await self.probe(action) == probed } }
            return
        }
        var text = ""
        if case .type(let typed) = action { text = typed } else if paste {
            let copied = await pasteboard()
            if isShell, copied?.isEmpty != false { throw GlideError(Self.unreadPaste) }
            text = copied ?? ""
        }
        guard !text.isEmpty else { return }
        if !app.isEmpty, !blocksCodeApps, !runsCommands { throw GlideError(Self.overheardCommand) }
        if isShell, TypedRules.recallsHistory(text) { throw GlideError(Self.recall) }
        if isShell, CommandFloor.drivesTheScreen(text) { throw GlideError(Self.screenByCommand) }
        let line = app.isEmpty ? "" : lineSoFar(app)
        let whole = line + text
        // Names, aliases and folders set on the lines before still count, and a quote on one of them must hide nothing.
        let (own, earlier) = app.isEmpty ? ("", "") : lock.withLock { (ran[app] ?? "", ranElsewhere(than: app)) }
        let before = earlier + own
        let isInText = isInText(app, after: own, typing: whole)
        for piece in line.isEmpty ? [text] : [text, whole] {
            if let why = CommandFloor.refusal(piece, isInText: isInText) { throw GlideError(CommandFloor.message(why)) }
        }
        if !before.isEmpty, let why = CommandFloor.refusal(own + whole, after: earlier) { throw GlideError(CommandFloor.message(why)) }
        if let why = doubt(whole, after: before) {
            try await askOrSkip("Type “\(whole.prefix(200))”?", because: why, ask: ask) { await self.probe(action) == probed }
        }
        startedForgotten(whole)
        if paste, await pasteboard() != text { throw GlideError("What would be pasted changed while it was checked, so it was not pasted. Look again.") }
        guard !app.isEmpty else { return lock.withLock { typedOn = nil } }
        // Only the last line can still be added to.
        let end = whole.lastIndex(where: \.isNewline)
        if let end { runs(String(whole[...end]), in: app) }
        lock.withLock {
            if typedOn?.app != app { typedOn = (app, "") }
            lines[app] = end.map { String(whole[whole.index(after: $0)...]) } ?? whole
            checkedLines[app] = lines[app]
            if let end { remember(String(whole[...end]), in: app) }
        }
    }

    private static let unreadPaste = "Glide could not read what would be pasted into the terminal, so nothing was pasted. Type the text instead."
    private static let recall = "Bringing back an earlier command would run text Glide has not read. Type the whole command instead."
    private static let editedLine = "Glide cannot follow a terminal line that is changed in its middle. Press ctrl+c to drop the line, then type the whole command again."
    private static let screenByCommand = "Clicks, key presses and page scripts from a command are not seen by Glide's checks, so it was not run. Do them with act instead."
    private static let mostRemembered = 20_000

    /// Whether what is typed now is a line of a text that `<<` began, typed line by line without a step in between.
    private func isInText(_ app: String, after own: String, typing line: String) -> Bool {
        // A full memory has lost its start, and with it a quote or the `<<` itself.
        guard !own.isEmpty, let typed = lock.withLock({ lostStart.contains(app) ? nil : typedOn }), typed.app == app, !typed.lines.isEmpty,
              // A control character would act as a key, and end the text unseen.
              !(own + line).unicodeScalars.contains(where: { $0.properties.generalCategory == .control && $0 != "\n" && $0 != "\t" }) else { return false }
        return CommandFloor.endsInText(own) && CommandFloor.endsInText(typed.lines)
    }

    /// Lines a terminal has been given in this task, for what they leave behind. Call with the lock held.
    /// Over the limit the oldest go first, so that the last `cd` still counts.
    private func remember(_ line: String, in app: String) {
        if typedOn?.app == app { typedOn?.lines += line }
        let all = (ran[app] ?? "") + line
        ran[app] = all
        let over = all.count - Self.mostRemembered
        guard over > 0 else { return }
        var kept = all.dropFirst(over).drop { !$0.isNewline }.dropFirst()
        // The rest of a text that `<<` began would be read as commands.
        if CommandFloor.endsInText(String(all[..<kept.startIndex])) { kept = "" }
        forgottenFiles.formUnion(CommandFloor.left(by: String(all.dropLast(kept.count)), folder: NSHomeDirectory()).files)
        ran[app] = String(kept)
        lostStart.insert(app)
    }

    /// The same for a whole command. Brackets and `set -e` keep its folder and its names out of the next one. Call with the lock held.
    /// Over the limit the longest goes first, and a download last, since what it unpacks has no name here.
    private func remember(command: String, folder: String, left: CommandFloor.Left) {
        commandsRun.append(("(set -e; cd '\(folder.replacingOccurrences(of: "'", with: #"'\''"#))'\n\(command)\n)\n", left))
        while commandsRun.reduce(0, { $0 + $1.text.utf8.count }) > Self.mostRemembered {
            let size = { (i: Int) in (self.commandsRun[i].left.isDownload ? 0 : 1, self.commandsRun[i].text.utf8.count) }
            guard let longest = commandsRun.indices.max(by: { size($0) < size($1) }) else { return }
            forgottenFiles.formUnion(commandsRun.remove(at: longest).left.files)
        }
    }

    /// Also when it only starts a script saved in `before` that does.
    private func deletesByAge(_ command: String, after before: String, folder: String? = nil) -> String? {
        let deletions = CommandFloor.deletionsByAge(before + command, folder: folder)
        return deletions > 0 && deletions > CommandFloor.deletionsByAge(before, folder: folder)
            ? "It deletes every file of that age or size in a main folder, such as Downloads." : nil
    }

    /// Why a command that starts a file whose text is no longer kept is asked about, or nil. `before`: a script in it can start one too.
    private func startsForgotten(_ command: String, after before: String, folder: String? = nil) -> String? {
        let files = lock.withLock { forgottenFiles }
        guard !files.isEmpty else { return nil }
        let started = CommandFloor.started(files, by: before + command, folder: folder)
        guard started.count > CommandFloor.started(files, by: before, folder: folder).count, let file = started.last else { return nil }
        return file == CommandFloor.anyFile ? "It may start a file from an archive that Glide can no longer check."
            : "It uses “\(file)”, saved earlier in this task, which Glide can no longer check."
    }

    /// One yes covers a file until it is saved again.
    private func startedForgotten(_ command: String, folder: String? = nil) {
        let files = lock.withLock { forgottenFiles }
        guard !files.isEmpty else { return }
        let started = CommandFloor.started(files, by: command, folder: folder)
        lock.withLock { forgottenFiles.subtract(started) }
    }

    /// What ran in this task outside of `app`, for the files it left. Call with the lock held.
    private func ranElsewhere(than app: String?) -> String {
        commandsRun.map(\.text).joined() + ran.filter { $0.key != app }.map { "(\n\($0.value)\n)\n" }.joined()
    }

    /// Why a command is asked about after what ran before it, or nil.
    private func doubt(_ command: String, after before: String, folder: String? = nil) -> String? {
        if let why = doubt(command, folder: folder) { return why }
        // A file saved or downloaded before and started by this one, unless that was asked about already.
        if !before.isEmpty {
            let doubts = CommandFloor.doubts(before + command, folder: folder)
            if doubts.count > CommandFloor.doubts(before, folder: folder).count { return doubts.last }
        }
        return deletesByAge(command, after: before, folder: folder) ?? startsForgotten(command, after: before, folder: folder)
    }

    /// Why a command is asked about for itself, or nil.
    private func doubt(_ text: String, folder: String? = nil) -> String? {
        if CommandFloor.endsSession(text) { return "It shuts down, restarts or logs out this Mac." }
        let (noSend, noDelete) = lock.withLock { (sendForbidden, deleteForbidden) }
        if noSend, CommandFloor.sends(text) { return Self.toldNotToSend }
        if noDelete, CommandFloor.changesFiles(text) { return Self.toldNotToDelete }
        return CommandFloor.doubt(text, folder: folder)
    }

    /// Keys that put text on a terminal's line without typing it, or run what is on it.
    private func checkShellKey(_ combo: String, times: Int, app: String, ask: (String) async -> ConfirmAnswer, holds: () async -> Bool) async throws {
        if TypedRules.recallsHistory(key: combo) { throw GlideError(Self.recall) }
        let line = lineSoFar(app)
        if !line.isEmpty, TypedRules.editsInside(combo) { throw GlideError(Self.editedLine) }
        if !line.isEmpty, TypedRules.runsLine(combo) {
            // Backspace may have made another command of it since it was typed.
            let (before, earlier) = lock.withLock { (ran[app] ?? "", ranElsewhere(than: app)) }
            if let why = CommandFloor.refusal(line, isInText: isInText(app, after: before, typing: line)) ?? CommandFloor.refusal(before + line, after: earlier) { throw GlideError(CommandFloor.message(why)) }
            if lock.withLock({ checkedLines[app] }) != line, let why = doubt(line, after: earlier + before) {
                try await askOrSkip("Run “\(line.prefix(200))”?", because: why, ask: ask, holds: holds)
                startedForgotten(line)
            }
        }
        if TypedRules.completes(combo), line.last?.isWhitespace == false {
            // Whatever starts like the last word may come out.
            let completed = line.hasSuffix("*") ? line : line + "*"
            if let why = CommandFloor.refusal(completed) { throw GlideError(CommandFloor.message(why)) }
            lock.withLock { lines[app] = completed }
        } else if !line.isEmpty, TypedRules.line(line, afterKey: combo, times: times).isEmpty, TypedRules.runsLine(combo) {
            lock.withLock { remember(line + "\n", in: app) }
        }
    }

    /// `run_command` may run the text: only on the user's own words in Unrestricted, and never what the floor refuses.
    func checkCommand(_ command: String, folder: String, ask: (String) async -> ConfirmAnswer) async throws {
        if lock.withLock({ halted }) { throw CancellationError() }
        guard runsCommands else {
            throw GlideError(asksNothing && !blocksCodeApps ? Self.overheardCommand
                : "Commands run only in Unrestricted, and only for a request the user typed or gave with the talk key. Do this in the apps on screen, or skip it "
                + "and tell the user the command, so they can run it themselves, and that Glide runs commands itself only in Unrestricted, in Settings > Safety.")
        }
        let before = lock.withLock {
            typedOn = nil
            return ranElsewhere(than: nil)
        }
        if let why = CommandFloor.refusal(command, folder: folder) ?? (before.isEmpty ? nil : CommandFloor.refusal(command, after: before, folder: folder)) {
            throw GlideError(CommandFloor.message(why))
        }
        if CommandFloor.drivesTheScreen(command) { throw GlideError(Self.screenByCommand) }
        if let why = doubt(command, after: before, folder: folder) { try await askOrSkip("Run “\(command.prefix(200))”?", because: why, ask: ask) { true } }
        startedForgotten(command, folder: folder)
        let left = CommandFloor.left(by: command, folder: folder)
        lock.withLock { remember(command: command, folder: folder, left: left) }
    }

    /// A question that waits two minutes at most. `holds`: whether what it was about is still there.
    private func askOrSkip(_ question: String, because why: String, about frame: CGRect? = nil, ask: (String) async -> ConfirmAnswer, holds: () async -> Bool) async throws {
        // Words overheard later are told apart in `why` itself.
        let why = AskReason.line(why, overheard: false, outside: blocksCodeApps)
        guard !gaveUpAsking else {
            skippedUnasked(ConfirmText.clean(question), why)
            throw GlideError(Unattended.skippedAtOnce)
        }
        let answer = await ConfirmWait.$seconds.withValue(Unattended.answerWithin) {
            await AskReason.$current.withValue(why) {
                await Self.$askingAbout.withValue(frame) { await asking { await ask(ConfirmText.clean(question)) } }
            }
        }
        try Task.checkCancellation()
        if lock.withLock({ halted }) { throw CancellationError() }
        answered(answer)
        guard answer == .yes else { throw GlideError(Unattended.refusal(answer)) }
        guard await holds() else { throw GlideError(Self.screenChanged) }
    }

    /// Nobody answered the last few questions, so the next one is not put to the user at all.
    var gaveUpAsking: Bool { lock.withLock { unanswered >= Unattended.mostUnanswered } }

    /// Told of a question that was skipped without a card, with its reason, on whatever thread it was met. Set once,
    /// before the first step.
    var skippedUnasked: (_ question: String, _ why: String) -> Void = { _, _ in }

    func answered(_ answer: ConfirmAnswer) { lock.withLock { unanswered = answer == .noAnswer ? unanswered + 1 : 0 } }
}

/// Which steps need the focused element read, how long to wait for it, and a short memory of the last answer.
enum FocusProbe {
    /// Only these keys act on the focused control (Return and Space press a Send button) or are judged by what it is
    /// (a paste, a key that types into a password field, ⌘⌫ in Finder).
    /// Other keys read the app alone, and an unreadable combo is probed to be safe.
    static func needsFocus(_ action: Action) -> Bool {
        guard case let .key(combo, _) = action else { return true }
        guard let (code, flags) = try? Keys.parse(combo) else { return true }
        return code == 36 || code == 49 || code == 76 || code == 51 && flags.contains(.maskCommand)
            || TypedRules.isPaste(combo: combo) || TypedRules.typesCharacter(combo)
    }

    static func isReturn(_ action: Action) -> Bool {
        guard case let .key(combo, _) = action else { return false }
        return (try? Keys.parse(combo))?.0 == 36
    }
}

/// A screen the gate can look at before a step.
protocol ProbedDesktop: AnyObject {
    var isBesideUser: Bool { get }
    /// The app the next keys are for.
    var targetApp: pid_t? { get }
    /// The window a task on Glide's own screen works in. Nil on the user's screen, where the one in front counts.
    var probedWindow: (pid: pid_t, window: AXUIElement)? { get }
    func screenRect(x: Double, y: Double, width: Double, height: Double) -> CGRect?
}

extension MacDesktop: ProbedDesktop {
    var probedWindow: (pid: pid_t, window: AXUIElement)? { nil }
}

enum AXProbe {
    private static func isGlideWindow(at point: CGPoint, passThroughNumbers: Set<Int>) -> Bool {
        // Fail closed when macOS does not return the window list.
        guard let windows = NeverTouch.windows() else { return true }
        return PassThroughWindow.isGlideWindow(at: point, in: windows, passThroughNumbers: passThroughNumbers)
    }

    /// With a `probedWindow`, keys are judged by what has the keyboard in that window, never by the user's.
    static func target(for action: Action, on desktop: ProbedDesktop) async -> ActionTarget? {
        let chosen = desktop.probedWindow
        let needsWindowCheck: Bool
        switch action {
        case .click, .drag: needsWindowCheck = true
        default: needsWindowCheck = false
        }
        let (frontApp, ignoredWindows) = await MainActor.run { () -> (NSRunningApplication?, Set<Int>) in
            let ignored: Set<Int> = needsWindowCheck ? Set((NSApp?.windows ?? []).filter(\.ignoresMouseEvents).map(\.windowNumber)) : []
            return (NSWorkspace.shared.frontmostApplication, ignored)
        }
        var app = desktop.isBesideUser ? chosen.flatMap { NSRunningApplication(processIdentifier: $0.pid) } : frontApp
        var element: AXUIElement?
        var bundle = app?.bundleIdentifier ?? ""
        var defaultButton = ""
        var pressedByReturn: AXUIElement?
        var hitsGlide = false
        switch action {
        case let .drag(fromX, fromY, x, y):
            guard let p = desktop.screenRect(x: x, y: y, width: 0, height: 0)?.origin else { return ActionTarget(app: bundle) }
            var drop = ActionTarget(app: owner(at: p, else: bundle).app, window: window(at: p)?.number,
                                    isGlide: isGlideWindow(at: p, passThroughNumbers: ignoredWindows))
            if let s = desktop.screenRect(x: fromX, y: fromY, width: 0, height: 0)?.origin {
                let (startApp, hit) = owner(at: s, else: bundle)
                let w = window(at: s)
                drop.dragStart = DragStart(app: startApp, role: hit.flatMap { value($0, kAXRoleAttribute) as? String } ?? "",
                                           window: w?.number, frame: w?.bounds ?? .null, point: s,
                                           isGlide: isGlideWindow(at: s, passThroughNumbers: ignoredWindows))
            }
            return drop
        case .key, .type:
            // The agent's keys go only to the key target and spoken ones to the front app; while they differ, the one that
            // can run what is typed is checked, so a switch between this check and the keys cannot skip the rules.
            if let pid = desktop.targetApp, pid != app?.processIdentifier, let other = NSRunningApplication(processIdentifier: pid),
               TypedRules.runsCode(other.bundleIdentifier ?? "") {
                app = other
                bundle = other.bundleIdentifier ?? ""
            }
        default:
            break
        }
        switch action {
        case let .click(x, y, _, _, _):
            guard let p = desktop.screenRect(x: x, y: y, width: 0, height: 0)?.origin else { return nil }
            hitsGlide = isGlideWindow(at: p, passThroughNumbers: ignoredWindows)
            if let prompt = SystemPrompt.app(at: p) { return ActionTarget(app: prompt, isGlide: hitsGlide) }
            element = AXAccess.element(at: p, timeout: 0.6)
            // Terminals with little Accessibility give no element; the app under the point still decides the code-app rules.
            guard element != nil else {
                let owner = SilentPress.owner(of: p).flatMap { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier }
                return ActionTarget(app: owner ?? bundle, isGlide: hitsGlide)
            }
            var pid: pid_t = 0
            if let element, AXUIElementGetPid(element, &pid) == .success {
                bundle = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? bundle
            }
            element = element.map(control)
        case .key, .type:
            guard FocusProbe.needsFocus(action) else { return ActionTarget(app: bundle) }
            // shortcut: a focused-element query that times out gives no role; it then counts as a password field only while macOS reports secure input, so typing in slow apps still works.
            if let pid = app?.processIdentifier, let root = AXAccess.application(pid, timeout: 0.6) {
                element = child(root, kAXFocusedUIElementAttribute)
                if let chosen, let focused = element, child(focused, kAXWindowAttribute).map({ CFEqual($0, chosen.window) }) != true { element = nil }
                if FocusProbe.isReturn(action), let window = chosen?.window ?? child(root, kAXFocusedWindowAttribute),
                   let button = child(window, kAXDefaultButtonAttribute) {
                    pressedByReturn = button
                    defaultButton = [kAXTitleAttribute, kAXDescriptionAttribute].lazy
                        .compactMap { value(button, $0) as? String }.first { !$0.isEmpty } ?? ""
                }
            }
        default:
            return nil
        }
        let button = RiskRules.isAnswer(defaultButton) ? pressedByReturn : nil
        guard let element else {
            return framed(ActionTarget(app: bundle, defaultButton: defaultButton, dialog: button.map(dialogText) ?? "", isGlide: hitsGlide), action, nil, pressedByReturn)
        }
        let role = value(element, kAXRoleAttribute) as? String ?? ""
        var keys = [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute, kAXHelpAttribute]
        if role == "AXStaticText" { keys.append(kAXValueAttribute) }
        var names = keys.compactMap { value(element, $0) as? String }.filter { !$0.isEmpty }
        // Web buttons often carry their label only in a child text node.
        if names.isEmpty, role == "AXButton" || role == "AXLink" {
            names = (value(element, kAXChildrenAttribute) as? [AXUIElement] ?? []).prefix(6)
                .compactMap { value($0, kAXValueAttribute) as? String }.filter { !$0.isEmpty }
        }
        let subrole = read(element, kAXSubroleAttribute)
        var target = ActionTarget(app: bundle, role: role, subrole: subrole.value as? String ?? "", names: names, defaultButton: defaultButton, isGlide: hitsGlide)
        if ["AXTextField", "AXTextArea", "AXComboBox"].contains(role), !target.isPassword {
            let protected = read(element, NSAccessibility.Attribute.containsProtectedContent.rawValue)
            if protected.value as? Bool == true {
                target.subrole = "AXSecureTextField"
            } else if subrole.timedOut || protected.timedOut {
                // Nobody knows yet that it is not a password field, so it is judged as one that could not be read.
                target.role = ""
            }
            if case .type(let text) = action, TabbedApps.hasTabs(bundle), target.subrole != "AXSearchField", WebAddress.opensSomething(text) {
                target.outsidePage = isOutsidePage(element)
            }
        }
        if role == "AXMenuItem", TypedRules.runsCode(bundle), (value(element, kAXMenuItemCmdCharAttribute) as? String)?.uppercased() == "V" {
            // Bit 3 says the shortcut has no ⌘.
            target.pastes = (value(element, kAXMenuItemCmdModifiersAttribute) as? Int ?? 0) & 8 == 0
        }
        let isButton = role == "AXButton" || role == "AXLink"
        let answer = isButton && names.contains(where: RiskRules.isAnswer) ? element : button
        target.dialog = answer.map(dialogText) ?? ""
        return framed(target, action, element, pressedByReturn)
    }

    /// Set when Glide itself read on the control that it pays, which Accessibility does not say.
    @TaskLocal static var paysHere = false

    /// Adds where the control is that a risky step presses. Other steps are not asked about, so nothing is read for them.
    private static func framed(_ target: ActionTarget, _ action: Action, _ element: AXUIElement?, _ defaultButton: AXUIElement?) -> ActionTarget {
        guard let risk = RiskRules.risk(of: action, on: target) else {
            guard paysHere, TabbedApps.hasTabs(target.app), let element else { return target }
            var target = target
            target.site = site(around: element)
            return target
        }
        let pressed = RiskRules.defaultButton(of: target, causing: risk) == nil ? element : defaultButton
        var target = target
        if risk == .pay, TabbedApps.hasTabs(target.app), let pressed { target.site = site(around: pressed) }
        guard let pressed, let p = value(pressed, kAXPositionAttribute), let s = value(pressed, kAXSizeAttribute),
              CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return target }
        var origin = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &origin), AXValueGetValue(s as! AXValue, .cgSize, &size),
              size.width > 1, size.height > 1 else { return target }
        var framed = target
        framed.frame.rect = CGRect(origin: origin, size: size)
        return framed
    }

    /// The site of the page `element` is on: the outermost one, since a card form is often another site's inside the shop's.
    /// At most about a second.
    private static func site(around element: AXUIElement) -> String {
        let deadline = Date().addingTimeInterval(1)
        var node: AXUIElement? = element, page: AXUIElement?
        for _ in 0..<100 {
            guard Date() < deadline else { return "" }
            guard let here = node else { break }
            let role = value(here, kAXRoleAttribute) as? String ?? ""
            if role == "AXWebArea" { page = here }
            if role == "AXWindow" { break }
            node = child(here, kAXParentAttribute)
        }
        return page.flatMap { value($0, kAXURLAttribute) as? URL }?.host.map(WebAddress.site) ?? ""
    }

    /// The title and text of the sheet or dialog around `button`, in order; empty when it is in none. At most about a second.
    private static func dialogText(around button: AXUIElement) -> String {
        let deadline = Date().addingTimeInterval(1)
        var node: AXUIElement? = button
        var dialog: AXUIElement?
        for _ in 0..<12 {
            guard let here = node, Date() < deadline else { return "" }
            let role = value(here, kAXRoleAttribute) as? String ?? "", subrole = value(here, kAXSubroleAttribute) as? String ?? ""
            if dialogRoles.contains(role) || dialogRoles.contains(subrole) {
                dialog = here
                break
            }
            if role == "AXWindow" { return "" }
            node = child(here, kAXParentAttribute)
        }
        guard let dialog else { return "" }
        var words = [value(dialog, kAXTitleAttribute) as? String ?? ""]
        var stack = [dialog]
        var seen = 0
        while let here = stack.popLast(), seen < 80, Date() < deadline {
            seen += 1
            AXUIElementSetMessagingTimeout(here, 0.6)
            let role = value(here, kAXRoleAttribute) as? String ?? ""
            if role == "AXStaticText" {
                words.append(value(here, kAXValueAttribute) as? String ?? "")
            } else if !["AXButton", "AXLink", "AXTextField", "AXTextArea", "AXComboBox"].contains(role) {
                stack += (value(here, kAXChildrenAttribute) as? [AXUIElement] ?? []).prefix(80).reversed()
            }
        }
        return String(words.filter { !$0.isEmpty }.joined(separator: " ").prefix(300))
    }

    private static let dialogRoles: Set<String> = ["AXSheet", "AXDialog", "AXSystemDialog", "AXApplicationDialog", "AXApplicationAlertDialog"]

    private static func child(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let found = value(element, attribute), CFGetTypeID(found) == AXUIElementGetTypeID() else { return nil }
        let child = found as! AXUIElement
        AXUIElementSetMessagingTimeout(child, 0.6)
        return child
    }

    /// The app under a point by Accessibility, else by the window there, else `fallback`; and the element hit.
    private static func owner(at p: CGPoint, else fallback: String) -> (app: String, hit: AXUIElement?) {
        var pid: pid_t = 0
        if let hit = AXAccess.element(at: p, timeout: 0.6), AXUIElementGetPid(hit, &pid) == .success {
            return (NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? fallback, hit)
        }
        if let owner = SilentPress.owner(of: p) { return (NSRunningApplication(processIdentifier: owner)?.bundleIdentifier ?? fallback, nil) }
        return (fallback, nil)
    }

    /// The ordinary window on top at a point, by the same rules as `SilentPress.owner`.
    private static func window(at point: CGPoint) -> (number: Int, bounds: CGRect)? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        for info in list {
            guard info[kCGWindowOwnerPID as String] as? pid_t != getpid(),
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict), bounds.contains(point),
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0
            else { continue }
            guard info[kCGWindowLayer as String] as? Int ?? 0 == 0 else {
                guard PassThroughWindow.isOne(owner: info[kCGWindowOwnerPID as String] as? pid_t, name: info[kCGWindowOwnerName as String] as? String ?? "")
                else { return nil }
                continue
            }
            guard let number = info[kCGWindowNumber as String] as? Int else { return nil }
            return (number, bounds)
        }
        return nil
    }

    /// A hit test returns the deepest node, often the text or icon inside the button.
    private static func control(_ hit: AXUIElement) -> AXUIElement {
        var element = hit
        for _ in 0..<4 {
            let role = value(element, kAXRoleAttribute) as? String ?? ""
            if ["AXButton", "AXLink", "AXMenuItem", "AXMenuButton"].contains(role) { return element }
            guard let parent = value(element, kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
            element = parent as! AXUIElement
        }
        return hit
    }

    /// Whether a browser's field is its own and not one of the page: its window is reached without passing a page. False when that cannot be told in time.
    private static func isOutsidePage(_ field: AXUIElement) -> Bool {
        let deadline = Date().addingTimeInterval(0.6)
        var node = child(field, kAXParentAttribute)
        for _ in 0..<40 {
            guard let here = node, Date() < deadline else { return false }
            switch value(here, kAXRoleAttribute) as? String {
            case "AXWebArea": return false
            case "AXWindow": return true
            default: node = child(here, kAXParentAttribute)
            }
        }
        return false
    }

    private static func value(_ element: AXUIElement, _ attribute: String) -> AnyObject? { read(element, attribute).value }

    private static func read(_ element: AXUIElement, _ attribute: String) -> (value: AnyObject?, timedOut: Bool) {
        var out: CFTypeRef?
        let answer = AXUIElementCopyAttributeValue(element, attribute as CFString, &out)
        return (answer == .success ? out : nil, answer == .cannotComplete)
    }
}
