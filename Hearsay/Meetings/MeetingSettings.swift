import Foundation

/// User preferences for meeting recording (UserDefaults-backed).
enum MeetingSettings {
    private static let silenceReminderKey = "meetingSilenceReminderMinutes"
    private static let autoStopKey = "meetingAutoStopSilenceMinutes"
    private static let suggestOnCallsKey = "meetingSuggestRecordingOnCalls"
    private static let keepAudioKey = "meetingKeepAudio"
    private static let speakerDetectionKey = "meetingSpeakerDetection"
    private static let suppressEchoKey = "meetingSuppressEcho"
    private static let livePreviewKey = "meetingLivePreview"
    private static let askAfterGoodbyesKey = "meetingAskAfterGoodbyes"
    private static let askWhenCallEndsKey = "meetingAskWhenCallEnds"
    private static let cleanUpAfterRecordingKey = "meetingCleanUpAfterRecording"
    private static let audioLimitKey = "meetingAudioLimitGB"

    static let silenceReminderChoices = [0, 2, 3, 5, 10, 15]
    static let autoStopChoices = [0, 10, 15, 30, 60]
    static let audioLimitChoices = [0, 1, 2, 5, 10, 25]

    /// Ask "still in a meeting?" after this many silent minutes (0 = never).
    static var silenceReminderMinutes: Int {
        get { integer(silenceReminderKey, default: 5) }
        set { UserDefaults.standard.set(newValue, forKey: silenceReminderKey) }
    }

    /// Stop recording by itself after this many silent minutes (0 = never).
    static var autoStopSilenceMinutes: Int {
        get { integer(autoStopKey, default: 15) }
        set { UserDefaults.standard.set(newValue, forKey: autoStopKey) }
    }

    /// Ask whether to stop when someone says goodbye and the call goes quiet.
    static var askAfterGoodbyes: Bool {
        get { bool(askAfterGoodbyesKey, default: true) }
        set { UserDefaults.standard.set(newValue, forKey: askAfterGoodbyesKey) }
    }

    /// Ask whether to stop when the call app stops using the microphone.
    static var askWhenCallEnds: Bool {
        get { bool(askWhenCallEndsKey, default: true) }
        set { UserDefaults.standard.set(newValue, forKey: askWhenCallEndsKey) }
    }

    /// Offer to record when Zoom, Teams, Meet, … start using the microphone.
    static var suggestRecordingOnCalls: Bool {
        get { bool(suggestOnCallsKey, default: true) }
        set { UserDefaults.standard.set(newValue, forKey: suggestOnCallsKey) }
    }

    /// Keep the compressed audio tracks next to the transcript.
    static var keepAudio: Bool {
        get { bool(keepAudioKey, default: true) }
        set { UserDefaults.standard.set(newValue, forKey: keepAudioKey) }
    }

    /// Split the call audio into individual speakers (Apple Silicon).
    static var speakerDetection: Bool {
        get { bool(speakerDetectionKey, default: true) }
        set { UserDefaults.standard.set(newValue, forKey: speakerDetectionKey) }
    }

    /// Hide mic segments that are just the call playing through your speakers.
    static var suppressEcho: Bool {
        get { bool(suppressEchoKey, default: true) }
        set { UserDefaults.standard.set(newValue, forKey: suppressEchoKey) }
    }

    /// Run the filler-word clean-up over a meeting once it's saved.
    static var cleanUpAfterRecording: Bool {
        get { bool(cleanUpAfterRecordingKey, default: true) }
        set { UserDefaults.standard.set(newValue, forKey: cleanUpAfterRecordingKey) }
    }

    /// Most disk space saved meeting audio may use, in GB (0 = no limit).
    /// Past it, the oldest meetings lose their audio; transcripts stay.
    static var audioLimitGB: Int {
        get { integer(audioLimitKey, default: 0) }
        set { UserDefaults.standard.set(newValue, forKey: audioLimitKey) }
    }

    /// Show words while someone is still talking (extra transcription work).
    static var livePreview: Bool {
        get { bool(livePreviewKey, default: true) }
        set { UserDefaults.standard.set(newValue, forKey: livePreviewKey) }
    }

    private static func integer(_ key: String, default value: Int) -> Int {
        UserDefaults.standard.object(forKey: key) == nil ? value : UserDefaults.standard.integer(forKey: key)
    }

    private static func bool(_ key: String, default value: Bool) -> Bool {
        UserDefaults.standard.object(forKey: key) == nil ? value : UserDefaults.standard.bool(forKey: key)
    }
}
