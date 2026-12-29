import Testing

import NodexCore

struct CommandDraftTests {
    private func draft(_ text: String) -> CommandDraft {
        var draft = CommandDraft()
        draft.text = text
        return draft
    }

    @Test
    func theSentDraftIsCleared() {
        var field = draft("sample")
        let sent = field
        field.text = "sample"  // The field writes back what it shows, without an edit.
        field.clear(afterSending: sent)
        #expect(field.text.isEmpty)
    }

    @Test
    func aNewerDraftStaysWhateverItsText() {
        for steps in [["other"], ["", "sample"], ["sample2", "sample"]] {
            var field = draft("sample")
            let sent = field
            for step in steps { field.text = step }
            field.clear(afterSending: sent)
            #expect(field.text == steps.last, "\(steps)")
        }
    }

    @Test
    func equalTextInOtherBytesIsAnEdit() {
        let composed = "echo caf\u{E9}", decomposed = "echo cafe\u{301}"
        #expect(composed == decomposed)
        var field = draft(composed)
        let sent = field
        field.text = decomposed
        field.clear(afterSending: sent)
        #expect(Array(field.text.utf8) == Array(decomposed.utf8))
    }

    @Test
    func aClearedDraftIsNotClearedAgain() {
        var field = draft("sample")
        let sent = field
        field.clear(afterSending: sent)
        field.text = "sample"
        field.clear(afterSending: sent)
        #expect(field.text == "sample")
    }
}
