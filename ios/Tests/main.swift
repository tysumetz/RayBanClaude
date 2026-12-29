import Foundation

// Tests for the logic in RayBanClaude/Core. Run with: ios/Tests/run.sh (macOS)

var failures = 0
var checks = 0

func check<T: Equatable>(_ actual: T, _ expected: T, _ name: String, line: Int = #line) {
    checks += 1
    guard actual != expected else { return }
    failures += 1
    print("FAIL line \(line) – \(name)\n  expected: \(expected)\n  actual:   \(actual)")
}

// MARK: Sentences for the voice

func stream(_ text: String, chunk: Int) -> [String] {
    var segmenter = SpeechSegmenter()
    var pieces: [String] = []
    var rest = Substring(text)
    while !rest.isEmpty {
        pieces += segmenter.feed(String(rest.prefix(chunk)))
        rest = rest.dropFirst(chunk)
    }
    if let last = segmenter.finish() { pieces.append(last) }
    return pieces
}

check(SpeechSegmenter.split("It's sunny. Bring water!"), ["It's sunny.", "Bring water!"], "two sentences")
check(SpeechSegmenter.split("It costs 3.50 dollars today. Good deal."), ["It costs 3.50 dollars today.", "Good deal."], "decimal point is no end")
check(SpeechSegmenter.split("Dr. Smith is in. Go now."), ["Dr. Smith is in.", "Go now."], "abbreviation")
check(SpeechSegmenter.split("Your shift starts at 4 p.m. today. Leave soon."), ["Your shift starts at 4 p.m. today.", "Leave soon."], "p.m.")
check(SpeechSegmenter.split("**Yes**, `sure`."), ["Yes, sure."], "no Markdown aloud")
check(SpeechSegmenter.split("See [the menu](https://x.com/a) or https://y.com/b now."), ["See the menu or the link now."], "no web addresses aloud")
check(SpeechSegmenter.split("I am J.A.R.V.I.S. and ready."), ["I am Jarvis and ready."], "name is pronounced")
check(SpeechSegmenter.split("I am J.A.R.V.i.S and ready."), ["I am Jarvis and ready."], "name in other spellings")
check(SpeechSegmenter.split("For a small local business, five hundred is fair. Then ask."), ["For a small local business,", "five hundred is fair.", "Then ask."], "first piece ends at a comma")
check(SpeechSegmenter.split("Yes, of course I can do that for you."), ["Yes, of course I can do that for you."], "too short for a comma cut")
check(SpeechSegmenter.split("…"), [], "nothing to say")
for size in [1, 2, 3, 7, 50] {
    check(stream("Sure. It's 3.5 miles, so leave at 4 p.m. today. Traffic is light!", chunk: size),
          ["Sure.", "It's 3.5 miles, so leave at 4 p.m. today.", "Traffic is light!"], "same pieces in chunks of \(size)")
}
var early = SpeechSegmenter()
check(early.feed("The first sentence is done. The second"), ["The first sentence is done."], "speaks before the answer is complete")
check(SpeechSegmenter.split(String(repeating: "word ", count: 120)).allSatisfy { $0.count <= 240 }, true, "endless sentence is cut")

// MARK: When are you done talking?

let base = EndpointPolicy.defaultPause
check(EndpointPolicy.pause(after: "What time does Target close", base: base), 0.75, "complete question")
check(EndpointPolicy.pause(after: "Remind me to", base: base) > 1.5, true, "clearly unfinished")
check(EndpointPolicy.pause(after: "I want to go to the gym and", base: base) > 1.5, true, "ends with and")
check(EndpointPolicy.pause(after: "What is this", base: base), 0.75, "ends with this but complete")
check(EndpointPolicy.pause(after: "What am I looking at", base: base), 0.75, "looking at")
check(EndpointPolicy.pause(after: "stop", base: base), 0.5, "stop is immediate")
check(EndpointPolicy.pause(after: "Call 602 555", base: base) > base, true, "digits")
check(EndpointPolicy.pause(after: "", base: base), base, "nothing said")
check(EndpointPolicy.pause(after: "and the", base: 3), 3.0, "never longer than three seconds")

// MARK: Interrupting without hearing itself

let spoken = "The best price for a small website is about eight hundred dollars."
check(EchoGuard.interruption(heard: "the best price for a small website", spoken: spoken, natural: true), nil, "own voice")
check(EchoGuard.interruption(heard: "the best prize for a small websites is", spoken: spoken, natural: true), nil, "own voice, slightly misheard")
check(EchoGuard.interruption(heard: "the best price stop", spoken: spoken, natural: false)?.text, "stop", "stop always works")
check(EchoGuard.interruption(heard: "the best price for hold on", spoken: spoken, natural: false)?.text, "hold on", "hold on")
let cut = EchoGuard.interruption(heard: "The best price for no I meant restaurants downtown", spoken: spoken, natural: true)
check(cut?.text, "no I meant restaurants downtown", "natural interruption")
check(cut?.skipWords, 4, "own words are skipped")
check(EchoGuard.strip("The best price for no I meant restaurants downtown please", skipWords: 4), "no I meant restaurants downtown please", "rest of the sentence")
check(EchoGuard.interruption(heard: "The best price for no I meant restaurants downtown", spoken: spoken, natural: false), nil, "loudspeaker: only clear words")
check(EchoGuard.interruption(heard: "please stop", spoken: "Press stop when you are done.", natural: false), nil, "it said stop itself")
check(EchoGuard.isEcho("about eight hundred dollars", of: spoken), true, "tail of its own answer")
check(EchoGuard.isEcho("how much for a restaurant website", of: spoken), false, "real follow-up")
check(EchoGuard.isEcho("yes", of: "Yes."), false, "short answers always count")

// MARK: Wake word

check(WakeWord.command(in: "Hey Jarvis, what time is it?"), "what time is it", "wake word")
check(WakeWord.command(in: "so anyway hey Jarvis call mom"), "call mom", "in the middle")
check(WakeWord.command(in: "Hey Jarvis"), "", "only the wake word")
check(WakeWord.command(in: "I told you about Jarvis yesterday"), nil, "just mentioned")
check(WakeWord.command(in: "Hey Claude what time is it"), nil, "old wake word is gone")

// MARK: Local commands

check(LocalCommand.parse("What time is it?"), .time, "time")
check(LocalCommand.parse("Hey Jarvis, what's the time please"), .time, "polite")
check(LocalCommand.parse("What time is it in Tokyo"), nil, "other place → Claude")
check(LocalCommand.parse("what time is my shift"), nil, "different question")
check(LocalCommand.parse("What's today's date?"), .date, "date")
check(LocalCommand.parse("Set a timer for 10 minutes"), .timer(seconds: 600), "timer")
check(LocalCommand.parse("set a timer for ten minutes please"), .timer(seconds: 600), "number word")
check(LocalCommand.parse("Set a timer for an hour and a half"), nil, "unclear → Claude")
check(LocalCommand.parse("set a timer for 1 hour and 20 minutes"), .timer(seconds: 4800), "two units")
check(LocalCommand.parse("set a timer for twenty five minutes"), .timer(seconds: 1500), "twenty five")
check(LocalCommand.parse("set a 5 minute timer"), .timer(seconds: 300), "5 minute timer")
check(LocalCommand.parse("set a timer for two and a half minutes"), .timer(seconds: 150), "half minutes")
check(LocalCommand.parse("set a timer for the pasta for 10 minutes"), nil, "named timer → Claude")
check(LocalCommand.parse("stop"), .stop, "stop")
check(LocalCommand.parse("never mind"), .stop, "never mind")
check(LocalCommand.parse("stop by the store on the way home"), nil, "stop in a sentence")
check(LocalCommand.parse("cancel the timer"), .cancelTimers, "cancel timer")
check(LocalCommand.parse(""), nil, "empty")
check(LocalCommand.spokenDuration(4800), "1 hour and 20 minutes", "duration aloud")
let utc = TimeZone(identifier: "UTC") ?? .current
check(LocalCommand.spokenTime(Date(timeIntervalSince1970: 0), timeZone: utc), "It's 12:00 AM.", "time aloud")
check(LocalCommand.spokenDate(Date(timeIntervalSince1970: 0), timeZone: utc), "It's Thursday, January 1.", "date aloud")

// MARK: Yes and no before calls and messages

check(SpokenConfirmation.answer(in: "Yes."), true, "yes")
check(SpokenConfirmation.answer(in: "yeah go ahead"), true, "go ahead")
check(SpokenConfirmation.answer(in: "send it"), true, "send it")
check(SpokenConfirmation.answer(in: "yes please call him"), true, "yes with extras")
check(SpokenConfirmation.answer(in: "no don't"), false, "no")
check(SpokenConfirmation.answer(in: "yes no wait"), false, "in doubt no")
check(SpokenConfirmation.answer(in: "call Chris"), nil, "a new call never confirms the waiting one")
check(SpokenConfirmation.answer(in: "okay what time does the gym open"), nil, "a question is no yes")
check(SpokenConfirmation.answer(in: ""), nil, "nothing")

// MARK: Which brain?

func tier(_ question: String, image: Bool = false) -> ModelTier { ModelRouter.decide(question: question, hasImage: image).tier }
check(tier("Call mom"), .fast, "call")
check(tier("Remind me to buy milk at 5"), .fast, "reminder")
check(tier("Who wrote Hamlet"), .fast, "simple fact")
check(tier("What's a good first price for a website"), .balanced, "price → careful")
check(tier("Should I take creatine with my heart condition"), .balanced, "health → careful")
check(tier("Why is the sky blue"), .balanced, "explanation")
check(tier("Think hard about my business plan"), .deep, "think hard")
check(ModelRouter.decide(question: "think hard about this", hasImage: false).effort, "high", "deep effort")
check(tier("What is this", image: true), .balanced, "photo")
check(tier("What's the weather today"), .balanced, "needs the web")

let list = """
{"data":[
 {"id":"claude-sonnet-5-5","display_name":"Claude Sonnet 5.5","line":"sonnet","lifecycle":"active","created_at":"2026-09-01T00:00:00Z"},
 {"id":"claude-sonnet-5-6","display_name":"Claude Sonnet 5.6","line":"sonnet","lifecycle":"active","created_at":"2026-12-01T00:00:00Z",
  "capabilities":{"effort":{"supported":true},"thinking":{"types":{"disabled":{"supported":false}}}}},
 {"id":"claude-sonnet-9","display_name":"Old","line":"sonnet","lifecycle":"deprecated","created_at":"2027-01-01T00:00:00Z"},
 {"id":"claude-haiku-5-5","display_name":"Claude Haiku 5.5","line":"haiku","created_at":"2026-08-01T00:00:00Z",
  "capabilities":{"effort":{"supported":true},"thinking":{"types":{"disabled":{"supported":true}}}}},
 {"id":"other","line":null,"created_at":"2027-01-01T00:00:00Z"}],"has_more":false}
"""
let catalog = ModelCatalog.parse(Data(list.utf8), now: Date())
check(catalog?.entry(for: .balanced).id, "claude-sonnet-5-6", "newest active model")
check(catalog?.entry(for: .fast).canDisableThinking, true, "capability read")
check(catalog?.entry(for: .deep).line, "opus", "missing line → built-in")
check(ModelCatalog.parse(Data("{}".utf8), now: Date()), nil, "unusable list")

// MARK: Stream

func run(_ lines: [String]) throws -> (text: String, result: StreamAccumulator, events: Int) {
    var accumulator = StreamAccumulator()
    var text = ""
    var events = 0
    for line in lines {
        guard let event = try accumulator.consume(line: line) else { continue }
        events += 1
        if case .text(let piece) = event { text += piece }
    }
    return (text, accumulator, events)
}

do {
    let answer = try run([
        "event: message_start",
        #"data: {"type":"message_start","message":{"content":[],"usage":{"input_tokens":25,"output_tokens":1}}}"#,
        #"data: {"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":"","signature":""}}"#,
        #"data: {"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"hm"}}"#,
        #"data: {"type":"content_block_delta","index":0,"delta":{"type":"signature_delta","signature":"abc"}}"#,
        #"data: {"type":"content_block_stop","index":0}"#,
        #"data: {"type":"ping"}"#,
        #"data: {"type":"content_block_start","index":1,"content_block":{"type":"text","text":""}}"#,
        #"data: {"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"Hel"}}"#,
        #"data: {"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"lo."}}"#,
        #"data: {"type":"content_block_stop","index":1}"#,
        #"data: {"type":"content_block_start","index":2,"content_block":{"type":"tool_use","id":"t1","name":"phone_action","input":{}}}"#,
        #"data: {"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"{\"action\":"}}"#,
        #"data: {"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"\"timer\"}"}}"#,
        #"data: {"type":"content_block_stop","index":2}"#,
        #"data: {"type":"message_delta","delta":{"stop_reason":"tool_use"},"usage":{"output_tokens":89}}"#,
        #"data: {"type":"message_stop"}"#,
    ])
    check(answer.text, "Hello.", "text arrives, thinking is not spoken")
    check(answer.result.isFinished, true, "finished")
    check(answer.result.stopReason, "tool_use", "stop reason")
    check(answer.result.content.count, 3, "all blocks are kept")
    check(answer.result.content[0]["signature"] as? String, "abc", "thinking block unchanged")
    check((answer.result.content[2]["input"] as? [String: Any])?["action"] as? String, "timer", "tool input put together")
    check(answer.result.usage["input_tokens"] as? Int, 25, "input tokens")
    check(answer.result.usage["output_tokens"] as? Int, 89, "newest output count")
    let broken = try run([#"data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"x"}}"#, "data: {broken"])
    check(broken.result.isFinished, false, "dropped connection is noticed")
} catch {
    check("\(error)", "", "stream must not throw")
}
do {
    _ = try run([#"data: {"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#])
    check(true, false, "error in the stream must be reported")
} catch {
    check((error as? StreamAccumulator.StreamError)?.type, "overloaded_error", "error type")
}

// MARK: Conversation

var context = ConversationContext()
let now = Date()
context.add(question: "What is this?", answer: "A mug.", image: Data([1]), at: now.addingTimeInterval(-20))
context.add(question: "And this?", answer: "A pen.", image: Data([2]), at: now.addingTimeInterval(-10))
check(context.messages(now: now).count, 4, "two turns")
check((context.messages(now: now)[0]["content"] as? [Any])?.count, 1, "older photo is not sent again")
check((context.messages(now: now)[2]["content"] as? [Any])?.count, 2, "newest photo stays for follow-ups")
check((context.messages(now: now.addingTimeInterval(600))[2]["content"] as? [Any])?.count, 1, "photo expires")
for index in 0..<40 { context.add(question: "q\(index)", answer: String(repeating: "a", count: 900), at: now) }
check(context.turns.count <= 12 && context.turns.reduce(0) { $0 + $1.answer.count } <= 9_000, true, "history stays small")

// MARK: Photo intent, speed, money, loudness

check(VisionIntent.needsImage("What am I looking at?"), true, "looking at")
check(VisionIntent.needsImage("What time does the gym open"), false, "no photo")
check(LatencySample(date: now, tier: "fast", sent: 0.8, firstText: 1.2, firstSound: 1.4, fullText: 2.8).oldWay.map { ($0 * 10).rounded() / 10 }, 3.5, "old way estimate")
check(LatencyLog.median([3, 1, 2]), 2, "median")
var ledger = SpendLedger()
let december = Date(timeIntervalSince1970: 1_797_000_000)
ledger.add(1.5, at: december)
ledger.add(0.5, at: december)
check(ledger.spent(in: december), 2.0, "adds up")
check(ledger.spent(in: december.addingTimeInterval(40 * 86_400)), 0, "new month starts at zero")
check(AudioLevels.normalize(0), 0, "silence")
check(AudioLevels.normalize(1), 1, "loud")

print("\(checks - failures) of \(checks) checks passed")
exit(failures == 0 ? 0 : 1)
