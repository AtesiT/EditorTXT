import SwiftUI
import Combine
import UniformTypeIdentifiers
import AppKit

final class EditorDocument: ObservableObject {
    @Published var text: String = "" {
        didSet {
            if !isLoadingText {
                isEdited = true
                scheduleStatsRecompute()
            } else {
                statsWorkItem?.cancel()
                recomputeStats()
            }
        }
    }
    
    private var isLoadingText = false
    private var statsWorkItem: DispatchWorkItem?
    private var isPresentingDiscardConfirmation = false
    
    @Published var fileURL: URL?
    @Published var isEdited: Bool = false
    private var fileEncoding: String.Encoding = .utf8
    private var openGeneration: Int = 0
    
    @Published var searchQuery: String = "" {
        didSet {
            currentMatchIndex = 0
            matchesCount = 0
        }
    }
    @Published var replaceQuery: String = ""
    @Published var isSearchBarVisible: Bool = false
    @Published var isReplaceRowVisible: Bool = false
    @Published var currentMatchIndex: Int = 0
    @Published var matchesCount: Int = 0
    @Published var replaceCurrentTrigger: Int = 0
    @Published var replaceAllTrigger: Int = 0
    
    @Published private(set) var characterCount: Int = 0
    @Published private(set) var wordCount: Int = 0
    @Published private(set) var lineCount: Int = 1
    
    weak var window: NSWindow?
    
    var displayName: String {
        fileURL?.lastPathComponent ?? "Untitled"
    }
    
    private func scheduleStatsRecompute() {
        statsWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.recomputeStats()
        }
        statsWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }
    
    private func recomputeStats() {
        var characters = 0
        var words = 0
        var lines = 1
        var inWord = false

        for character in text {
            characters += 1
            if character.isNewline {
                lines += 1
            }
            if character.isWhitespace || character.isNewline {
                inWord = false
            } else {
                if !inWord {
                    words += 1
                }
                inWord = true
            }
        }

        characterCount = characters
        wordCount = words
        lineCount = lines
    }
    
    func newDocument() {
        confirmDiscardChanges { [weak self] canProceed in
            guard let self = self, canProceed else { return }

            self.isSearchBarVisible = false
            self.isReplaceRowVisible = false
            self.searchQuery = ""
            self.replaceQuery = ""
            self.currentMatchIndex = 0
            self.matchesCount = 0

            self.openGeneration += 1
            self.fileEncoding = .utf8
            self.isLoadingText = true
            self.text = ""
            self.isLoadingText = false
            self.fileURL = nil
            self.isEdited = false
        }
    }
    
    func openFile() {
        confirmDiscardChanges { [weak self] canProceed in
            guard let self = self, canProceed else { return }

            let panel = NSOpenPanel()
            panel.allowedContentTypes = [.text, .plainText]
            panel.allowsMultipleSelection = false
            panel.canChooseDirectories = false

            let handleResult: (NSApplication.ModalResponse) -> Void = { response in
                guard response == .OK, let url = panel.url else { return }

                self.openGeneration += 1
                let generation = self.openGeneration

                DispatchQueue.global(qos: .userInitiated).async {
                    let result = self.readTextContent(from: url)

                    DispatchQueue.main.async {
                        guard generation == self.openGeneration else { return }

                        guard let result = result else {
                            self.showError("Не удалось открыть файл: неизвестная или неподдерживаемая кодировка.")
                            return
                        }

                        self.isSearchBarVisible = false
                        self.isReplaceRowVisible = false
                        self.searchQuery = ""
                        self.replaceQuery = ""
                        self.currentMatchIndex = 0
                        self.matchesCount = 0

                        self.fileEncoding = result.encoding
                        self.isLoadingText = true
                        self.text = result.content
                        self.isLoadingText = false
                        self.fileURL = url
                        self.isEdited = false
                    }
                }
            }

            if let window = self.window, window.isVisible, window.attachedSheet == nil {
                panel.beginSheetModal(for: window, completionHandler: handleResult)
            } else {
                handleResult(panel.runModal())
            }
        }
    }
    
    private func readTextContent(from url: URL) -> (content: String, encoding: String.Encoding)? {
        var detectedEncoding: String.Encoding = .utf8
        if let content = try? String(contentsOf: url, usedEncoding: &detectedEncoding) {
            return (content, detectedEncoding)
        }

        let fallbackEncodings: [String.Encoding] = [.utf8, .windowsCP1251, .utf16, .isoLatin1]
        for encoding in fallbackEncodings {
            if let content = try? String(contentsOf: url, encoding: encoding) {
                return (content, encoding)
            }
        }

        return nil
    }
    
    func saveFile(completion: ((Bool) -> Void)? = nil) {
        if let url = fileURL {
            openGeneration += 1
            let success = writeToFile(url: url)
            if success {
                isEdited = false
            }
            completion?(success)
        } else {
            saveFileAs(completion: completion)
        }
    }
    
    func saveFileAs(completion: ((Bool) -> Void)? = nil) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.text, .plainText]
        panel.canCreateDirectories = true

        var defaultName = displayName
        if (defaultName as NSString).pathExtension.isEmpty {
            defaultName += ".txt"
        }
        panel.nameFieldStringValue = defaultName

        let handleResult: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self = self else {
                completion?(false)
                return
            }
            guard response == .OK, let url = panel.url else {
                completion?(false)
                return
            }

            self.openGeneration += 1
            let success = self.writeToFile(url: url)
            if success {
                self.fileURL = url
                self.isEdited = false
            }
            completion?(success)
        }

        if let window = window, window.isVisible, window.attachedSheet == nil {
            panel.beginSheetModal(for: window, completionHandler: handleResult)
        } else {
            handleResult(panel.runModal())
        }
    }
    
    @discardableResult
    private func writeToFile(url: URL) -> Bool {
        do {
            try text.write(to: url, atomically: true, encoding: fileEncoding)
            return true
        } catch {
            showError("Не удалось сохранить файл: \(error.localizedDescription)")
            return false
        }
    }
    
    func confirmDiscardChanges(completion: @escaping (Bool) -> Void) {
        guard isEdited else {
            completion(true)
            return
        }

        if isPresentingDiscardConfirmation {
            completion(false)
            return
        }

        isPresentingDiscardConfirmation = true

        let alert = NSAlert()
        alert.messageText = "Сохранить изменения перед закрытием?"
        alert.informativeText = "Несохранённые изменения будут потеряны."
        alert.addButton(withTitle: "Сохранить")
        alert.addButton(withTitle: "Не сохранять")
        alert.addButton(withTitle: "Отмена")

        let handleResponse: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self = self else {
                completion(false)
                return
            }
            self.isPresentingDiscardConfirmation = false
            switch response {
            case .alertFirstButtonReturn:
                self.saveFile { success in
                    completion(success && !self.isEdited)
                }
            case .alertSecondButtonReturn:
                completion(true)
            default:
                completion(false)
            }
        }

        if let window = window, window.isVisible, window.attachedSheet == nil {
            alert.beginSheetModal(for: window, completionHandler: handleResponse)
        } else {
            handleResponse(alert.runModal())
        }
    }
    
    private func showError(_ message: String) {
        let present = { [weak self] in
            guard let self = self else { return }
            let alert = NSAlert()
            alert.messageText = "Ошибка"
            alert.informativeText = message
            alert.alertStyle = .warning
            
            if let window = self.window, window.isVisible, window.attachedSheet == nil {
                alert.beginSheetModal(for: window, completionHandler: nil)
            } else {
                alert.runModal()
            }
        }
        
        DispatchQueue.main.async(execute: present)
    }
}

final class WindowAccessorCoordinator: NSObject, NSWindowDelegate {
    var document: EditorDocument?
    private var allowClose = false
    weak var configuredWindow: NSWindow?

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if allowClose {
            return true
        }

        guard let document = document else { return true }

        if !document.isEdited {
            return true
        }

        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            document.confirmDiscardChanges { [weak self] canClose in
                guard let self = self, canClose else { return }
                self.allowClose = true
                DispatchQueue.main.async {
                    sender.close()
                    self.allowClose = false
                }
            }
        }

        return false
    }

    func detach() {
        configuredWindow = nil
    }
}

struct WindowAccessor: NSViewRepresentable {
    let document: EditorDocument
    let title: String
    let isEdited: Bool
    let representedURL: URL?

    func makeCoordinator() -> WindowAccessorCoordinator {
        WindowAccessorCoordinator()
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            configure(view, context: context)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        configure(nsView, context: context)
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: WindowAccessorCoordinator) {
        coordinator.detach()
    }

    private func configure(_ view: NSView, context: Context) {
        guard let window = view.window else { return }

        if window.delegate !== context.coordinator {
            window.delegate = context.coordinator
        }
        context.coordinator.configuredWindow = window
        context.coordinator.document = document
        document.window = window

        window.title = title
        window.isDocumentEdited = isEdited
        window.representedURL = representedURL
    }
}

struct StatusBarView: View {
    let characterCount: Int
    let wordCount: Int
    let lineCount: Int

    var body: some View {
        HStack {
            Text("Символов: \(characterCount)")
            Divider().frame(height: 12)
            Text("Слов: \(wordCount)")
            Divider().frame(height: 12)
            Text("Строк: \(lineCount)")
            Spacer()
        }
        .font(.caption)
        .foregroundColor(.secondary)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
    }
}

struct SearchBarView: View {
    @Binding var searchQuery: String
    let matchesCount: Int
    let currentMatchIndex: Int
    var onNext: () -> Void
    var onPrevious: () -> Void
    var onClose: () -> Void
    var onToggleReplace: () -> Void

    @FocusState private var isSearchFieldFocused: Bool

    var body: some View {
        HStack(spacing: 8) {
            TextField("Поиск", text: $searchQuery)
                .textFieldStyle(.roundedBorder)
                .focused($isSearchFieldFocused)
                .onSubmit {
                    onNext()
                }
                .onAppear {
                    isSearchFieldFocused = true
                }

            Text(matchesCount > 0 ? "\(currentMatchIndex + 1)/\(matchesCount)" : "0/0")
                .font(.caption)
                .foregroundColor(.secondary)
                .frame(minWidth: 40)

            Button(action: onPrevious) {
                Image(systemName: "chevron.up")
            }
            .disabled(matchesCount == 0)
            .accessibilityLabel("Предыдущее совпадение")

            Button(action: onNext) {
                Image(systemName: "chevron.down")
            }
            .disabled(matchesCount == 0)
            .accessibilityLabel("Следующее совпадение")

            Button(action: onToggleReplace) {
                Image(systemName: "arrow.triangle.2.circlepath")
            }
            .accessibilityLabel("Показать замену")

            Button(action: onClose) {
                Image(systemName: "xmark")
            }
            .accessibilityLabel("Закрыть поиск")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
    }
}

struct ReplaceBarView: View {
    @Binding var replaceQuery: String
    var onReplace: () -> Void
    var onReplaceAll: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            TextField("Заменить на", text: $replaceQuery)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    onReplace()
                }

            Button("Заменить", action: onReplace)
            Button("Заменить всё", action: onReplaceAll)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
    }
}

final class LineNumberRulerView: NSRulerView {
    weak var textView: NSTextView?

    override var isFlipped: Bool { true }

    init(textView: NSTextView) {
        self.textView = textView
        super.init(scrollView: textView.enclosingScrollView, orientation: .verticalRuler)
        self.clientView = textView
        self.ruleThickness = 50
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let textView = textView,
              let layoutManager = textView.layoutManager,
              let textContainer = textView.textContainer else { return }

        let content = textView.string as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10),
            .foregroundColor: NSColor.secondaryLabelColor
        ]

        if content.length == 0 {
            let lineRectInScrollView = textView.convert(
                NSRect(x: 0, y: textView.textContainerInset.height, width: 1, height: 1),
                to: nil
            )
            let lineRectInRuler = self.convert(lineRectInScrollView, from: nil)
            let numberString = "1"
            let stringSize = numberString.size(withAttributes: attributes)
            let drawRect = NSRect(
                x: self.ruleThickness - stringSize.width - 6,
                y: lineRectInRuler.minY,
                width: stringSize.width,
                height: stringSize.height
            )
            numberString.draw(in: drawRect, withAttributes: attributes)
            return
        }

        let visibleRect = textView.visibleRect
        let glyphRange = layoutManager.glyphRange(forBoundingRect: visibleRect, in: textContainer)
        let characterRange = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)

        var lineNumber = 1
        if characterRange.location > 0 {
            lineNumber = content.substring(to: characterRange.location)
                .components(separatedBy: "\n").count
        }

        var lastDrawnLineNumber = 0

        layoutManager.enumerateLineFragments(forGlyphRange: glyphRange) { rectForLine, _, _, glyphRangeForLine, _ in
            let charRangeForLine = layoutManager.characterRange(forGlyphRange: glyphRangeForLine, actualGlyphRange: nil)

            let isFirstFragmentOfLine: Bool
            if charRangeForLine.location == 0 {
                isFirstFragmentOfLine = true
            } else {
                let prevChar = content.character(at: charRangeForLine.location - 1)
                isFirstFragmentOfLine = (prevChar == 10)
            }

            if isFirstFragmentOfLine && lineNumber != lastDrawnLineNumber {
                let lineRectInScrollView = textView.convert(rectForLine, to: nil)
                let lineRectInRuler = self.convert(lineRectInScrollView, from: nil)

                let numberString = "\(lineNumber)"
                let stringSize = numberString.size(withAttributes: attributes)

                let drawRect = NSRect(
                    x: self.ruleThickness - stringSize.width - 6,
                    y: lineRectInRuler.minY + (lineRectInRuler.height - stringSize.height) / 2,
                    width: stringSize.width,
                    height: stringSize.height
                )

                numberString.draw(in: drawRect, withAttributes: attributes)
                lastDrawnLineNumber = lineNumber
            }

            if charRangeForLine.location + charRangeForLine.length < content.length {
                let nextChar = content.character(at: charRangeForLine.location + charRangeForLine.length)
                if nextChar == 10 {
                    lineNumber += 1
                }
            }
        }
    }
}

struct EditorTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var searchQuery: String
    @Binding var currentMatchIndex: Int
    @Binding var matchesCount: Int
    let isSearchBarVisible: Bool
    let replaceCurrentTrigger: Int
    let replaceAllTrigger: Int
    let replaceQuery: String

    func makeCoordinator() -> Coordinator {
        let coordinator = Coordinator(self)
        coordinator.lastReplaceCurrentTrigger = replaceCurrentTrigger
        coordinator.lastReplaceAllTrigger = replaceAllTrigger
        return coordinator
    }

    func makeNSView(context: Context) -> NSScrollView {
        let textView = NSTextView()
        textView.isRichText = false
        textView.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.delegate = context.coordinator
        textView.string = text
        textView.allowsUndo = true
        textView.isEditable = true
        textView.isSelectable = true
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]

        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false

        let initialSize = NSSize(width: 600, height: 400)
        scrollView.frame = NSRect(origin: .zero, size: initialSize)
        textView.frame = NSRect(origin: .zero, size: initialSize)

        textView.minSize = NSSize(width: 0, height: initialSize.height)
        textView.maxSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.heightTracksTextView = false
        textView.textContainer?.containerSize = NSSize(
            width: initialSize.width,
            height: CGFloat.greatestFiniteMagnitude
        )

        scrollView.documentView = textView

        let rulerView = LineNumberRulerView(textView: textView)
        scrollView.verticalRulerView = rulerView
        scrollView.hasVerticalRuler = true
        scrollView.rulersVisible = true

        scrollView.contentView.postsBoundsChangedNotifications = true
        let observer = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: scrollView.contentView,
            queue: .main
        ) { [weak rulerView] _ in
            rulerView?.needsDisplay = true
        }
        context.coordinator.boundsObserver = observer

        context.coordinator.textView = textView

        return scrollView
    }

    static func dismantleNSView(_ nsView: NSScrollView, coordinator: Coordinator) {
        if let observer = coordinator.boundsObserver {
            NotificationCenter.default.removeObserver(observer)
            coordinator.boundsObserver = nil
        }
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        guard let textView = nsView.documentView as? NSTextView else { return }

        if textView.string != text, !context.coordinator.isUpdatingFromTextView {
            let coordinator = context.coordinator
            coordinator.invalidateHighlightCache()
            DispatchQueue.main.async { [weak textView, weak nsView] in
                guard let textView = textView, let nsView = nsView else { return }
                guard textView.string != text else { return }
                textView.string = text
                textView.undoManager?.removeAllActions()
                textView.setSelectedRange(NSRange(location: 0, length: 0))
                textView.scrollRangeToVisible(NSRange(location: 0, length: 0))
                nsView.verticalRulerView?.needsDisplay = true
                coordinator.refreshSearch(
                    textView: textView,
                    searchQuery: searchQuery,
                    isSearchBarVisible: isSearchBarVisible,
                    currentMatchIndex: currentMatchIndex,
                    setCurrentMatchIndex: { currentMatchIndex = $0 },
                    setMatchesCount: { matchesCount = $0 }
                )
            }
            return
        }

        if context.coordinator.lastReplaceCurrentTrigger != replaceCurrentTrigger {
            context.coordinator.lastReplaceCurrentTrigger = replaceCurrentTrigger
            DispatchQueue.main.async {
                context.coordinator.replaceCurrentMatch(
                    textView: textView,
                    replaceQuery: replaceQuery,
                    query: searchQuery,
                    currentMatchIndex: currentMatchIndex
                )
            }
        }

        if context.coordinator.lastReplaceAllTrigger != replaceAllTrigger {
            context.coordinator.lastReplaceAllTrigger = replaceAllTrigger
            DispatchQueue.main.async {
                context.coordinator.replaceAllMatches(
                    textView: textView,
                    replaceQuery: replaceQuery,
                    query: searchQuery
                )
            }
        }

        context.coordinator.refreshSearch(
            textView: textView,
            searchQuery: searchQuery,
            isSearchBarVisible: isSearchBarVisible,
            currentMatchIndex: currentMatchIndex,
            setCurrentMatchIndex: { currentMatchIndex = $0 },
            setMatchesCount: { matchesCount = $0 }
        )
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: EditorTextView
        weak var textView: NSTextView?

        var boundsObserver: NSObjectProtocol?

        var cachedSearchedText: String?
        var cachedQuery: String?
        var cachedRanges: [NSRange] = []

        var lastReportedMatchesCount: Int = -1

        var isHighlightCleared = true
        var lastHighlightedRanges: [NSRange] = []
        var lastHighlightedIndex: Int = -1

        var lastReplaceCurrentTrigger: Int = 0
        var lastReplaceAllTrigger: Int = 0
        
        var isUpdatingFromTextView = false

        init(_ parent: EditorTextView) {
            self.parent = parent
        }

        deinit {
            if let observer = boundsObserver {
                NotificationCenter.default.removeObserver(observer)
            }
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            isUpdatingFromTextView = true
            parent.text = textView.string
            isUpdatingFromTextView = false
            textView.enclosingScrollView?.verticalRulerView?.needsDisplay = true
        }

        func refreshSearch(
            textView: NSTextView,
            searchQuery: String,
            isSearchBarVisible: Bool,
            currentMatchIndex: Int,
            setCurrentMatchIndex: @escaping (Int) -> Void,
            setMatchesCount: @escaping (Int) -> Void
        ) {
            guard isSearchBarVisible, !searchQuery.isEmpty else {
                clearHighlightIfNeeded(textView: textView)
                reportMatchesCountIfNeeded(0) { count in
                    setMatchesCount(count)
                }
                return
            }

            let ranges: [NSRange]
            if cachedSearchedText == textView.string, cachedQuery == searchQuery {
                ranges = cachedRanges
            } else {
                ranges = matches(in: textView.string, query: searchQuery)
                cachedSearchedText = textView.string
                cachedQuery = searchQuery
                cachedRanges = ranges
            }

            if !ranges.isEmpty, currentMatchIndex >= ranges.count {
                let clampedIndex = ranges.count - 1
                DispatchQueue.main.async {
                    setCurrentMatchIndex(clampedIndex)
                }
            }

            let effectiveIndex = ranges.isEmpty ? 0 : min(currentMatchIndex, ranges.count - 1)

            highlightIfNeeded(textView: textView, ranges: ranges, currentMatchIndex: effectiveIndex)
            reportMatchesCountIfNeeded(ranges.count) { count in
                setMatchesCount(count)
            }
        }
        
        func matches(in text: String, query: String) -> [NSRange] {
            guard !query.isEmpty else { return [] }

            var ranges: [NSRange] = []
            let nsText = text as NSString
            var searchRange = NSRange(location: 0, length: nsText.length)

            while true {
                let foundRange = nsText.range(
                    of: query,
                    options: [.caseInsensitive],
                    range: searchRange
                )
                if foundRange.location == NSNotFound { break }

                ranges.append(foundRange)

                let nextLocation = foundRange.location + foundRange.length
                guard nextLocation < nsText.length else { break }
                searchRange = NSRange(location: nextLocation, length: nsText.length - nextLocation)
            }

            return ranges
        }

        func highlightIfNeeded(textView: NSTextView, ranges: [NSRange], currentMatchIndex: Int) {
            if ranges == lastHighlightedRanges && currentMatchIndex == lastHighlightedIndex {
                return
            }
            highlight(textView: textView, ranges: ranges, currentMatchIndex: currentMatchIndex)
            lastHighlightedRanges = ranges
            lastHighlightedIndex = currentMatchIndex
            isHighlightCleared = ranges.isEmpty
        }

        private func highlight(textView: NSTextView, ranges: [NSRange], currentMatchIndex: Int) {
            guard let textStorage = textView.textStorage else { return }

            textStorage.beginEditing()

            for range in lastHighlightedRanges {
                if range.location + range.length <= textStorage.length {
                    textStorage.removeAttribute(.backgroundColor, range: range)
                }
            }

            for (index, range) in ranges.enumerated() {
                if range.location + range.length <= textStorage.length {
                    let color: NSColor = index == currentMatchIndex ? .systemOrange : .systemYellow
                    textStorage.addAttribute(.backgroundColor, value: color, range: range)
                }
            }

            textStorage.endEditing()

            if currentMatchIndex >= 0, currentMatchIndex < ranges.count {
                let range = ranges[currentMatchIndex]
                textView.scrollRangeToVisible(range)
            }
        }

        func clearHighlightIfNeeded(textView: NSTextView) {
            lastHighlightedRanges = []
            lastHighlightedIndex = -1

            if !isHighlightCleared, let textStorage = textView.textStorage {
                textStorage.removeAttribute(.backgroundColor, range: NSRange(location: 0, length: textStorage.length))
            }
            isHighlightCleared = true

            cachedSearchedText = nil
            cachedQuery = nil
            cachedRanges = []
        }

        func invalidateHighlightCache() {
            if let textView = textView, let textStorage = textView.textStorage, !isHighlightCleared {
                textStorage.beginEditing()
                textStorage.removeAttribute(.backgroundColor, range: NSRange(location: 0, length: textStorage.length))
                textStorage.endEditing()
                isHighlightCleared = true
            }
            cachedSearchedText = nil
            cachedQuery = nil
            cachedRanges = []
            lastHighlightedRanges = []
            lastHighlightedIndex = -1
            lastReportedMatchesCount = -1
        }

        func reportMatchesCountIfNeeded(_ count: Int, onChange: @escaping (Int) -> Void) {
            guard count != lastReportedMatchesCount else { return }
            lastReportedMatchesCount = count
            DispatchQueue.main.async {
                onChange(count)
            }
        }

        func replaceCurrentMatch(textView: NSTextView, replaceQuery: String, query: String, currentMatchIndex: Int) {
            let ranges = matches(in: textView.string, query: query)
            guard currentMatchIndex >= 0, currentMatchIndex < ranges.count else { return }

            performReplace(textView: textView, ranges: [ranges[currentMatchIndex]], with: replaceQuery, actionName: "Заменить")
            invalidateHighlightCache()
        }

        func replaceAllMatches(textView: NSTextView, replaceQuery: String, query: String) {
            let ranges = matches(in: textView.string, query: query)
            guard !ranges.isEmpty else { return }

            performReplace(textView: textView, ranges: ranges, with: replaceQuery, actionName: "Заменить всё")
            invalidateHighlightCache()
        }

        private func performReplace(textView: NSTextView, ranges: [NSRange], with replacement: String, actionName: String) {
            guard let textStorage = textView.textStorage else { return }

            let undoManager = textView.undoManager
            undoManager?.beginUndoGrouping()
            undoManager?.setActionName(actionName)

            textStorage.beginEditing()
            for range in ranges.sorted(by: { $0.location > $1.location }) {
                textStorage.replaceCharacters(in: range, with: replacement)
            }
            textStorage.endEditing()

            undoManager?.endUndoGrouping()

            parent.text = textView.string
            textView.didChangeText()
        }
    }
}

struct ContentView: View {
    @EnvironmentObject private var document: EditorDocument

    var body: some View {
        VStack(spacing: 0) {
            if document.isSearchBarVisible {
                SearchBarView(
                    searchQuery: $document.searchQuery,
                    matchesCount: document.matchesCount,
                    currentMatchIndex: document.currentMatchIndex,
                    onNext: {
                        guard document.matchesCount > 0 else { return }
                        document.currentMatchIndex = (document.currentMatchIndex + 1) % document.matchesCount
                    },
                    onPrevious: {
                        guard document.matchesCount > 0 else { return }
                        document.currentMatchIndex = (document.currentMatchIndex - 1 + document.matchesCount) % document.matchesCount
                    },
                    onClose: {
                        document.isSearchBarVisible = false
                        document.isReplaceRowVisible = false
                        document.searchQuery = ""
                    },
                    onToggleReplace: {
                        document.isReplaceRowVisible.toggle()
                    }
                )

                if document.isReplaceRowVisible {
                    ReplaceBarView(
                        replaceQuery: $document.replaceQuery,
                        onReplace: {
                            document.replaceCurrentTrigger += 1
                        },
                        onReplaceAll: {
                            document.replaceAllTrigger += 1
                        }
                    )
                }

                Divider()
            }

            EditorTextView(
                text: $document.text,
                searchQuery: $document.searchQuery,
                currentMatchIndex: $document.currentMatchIndex,
                matchesCount: $document.matchesCount,
                isSearchBarVisible: document.isSearchBarVisible,
                replaceCurrentTrigger: document.replaceCurrentTrigger,
                replaceAllTrigger: document.replaceAllTrigger,
                replaceQuery: document.replaceQuery
            )

            Divider()

            StatusBarView(
                characterCount: document.characterCount,
                wordCount: document.wordCount,
                lineCount: document.lineCount
            )
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button(action: { document.newDocument() }) {
                    Image(systemName: "doc.badge.plus")
                }
                .accessibilityLabel("Новый документ")

                Button(action: { document.openFile() }) {
                    Image(systemName: "folder")
                }
                .accessibilityLabel("Открыть файл")

                Button(action: { document.saveFile() }) {
                    Image(systemName: "square.and.arrow.down")
                }
                .accessibilityLabel("Сохранить файл")

                Button(action: {
                    if document.isSearchBarVisible {
                        document.isSearchBarVisible = false
                        document.isReplaceRowVisible = false
                        document.searchQuery = ""
                    } else {
                        document.isReplaceRowVisible = false
                        document.isSearchBarVisible = true
                    }
                }) {
                    Image(systemName: "magnifyingglass")
                }
                .accessibilityLabel("Поиск")
            }
        }
        .background(
            WindowAccessor(
                document: document,
                title: document.displayName,
                isEdited: document.isEdited,
                representedURL: document.fileURL
            )
        )
    }
}
