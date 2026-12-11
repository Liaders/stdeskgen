        let secretChannel = FlutterMethodChannel(name: "statusdesk/secret-clipboard", binaryMessenger: registrar.messenger)
        secretChannel.setMethodCallHandler { call, result in
            guard call.method == "copy", let password = call.arguments as? String else {
                result(false)
                return
            }
            let board = NSPasteboard.general
            // Materialize the old items so a failed write can restore them.
            let previous: [NSPasteboardItem] = (board.pasteboardItems ?? []).map { item in
                let copy = NSPasteboardItem()
                for type in item.types {
                    if let data = item.data(forType: type) { copy.setData(data, forType: type) }
                }
                return copy
            }
            let item = NSPasteboardItem()
            item.setString(password, forType: .string)
            item.setData(Data([1]), forType: NSPasteboard.PasteboardType("StatusDesk.SecretClipboard.v1"))
            item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
            board.clearContents()
            guard board.writeObjects([item]) else {
                board.clearContents()
                board.writeObjects(previous)
                result(false)
                return
            }
            result(true)
        }
