[CCode (cheader_filename = "whisper-shim.h")]
namespace WhisperShim {
    [CCode (cname = "marquee_whisper_transcribe")]
    public string? transcribe (string model, [CCode (array_length_type = "int")] float[] samples, string language,
                               GLib.Cancellable cancellable);
}
