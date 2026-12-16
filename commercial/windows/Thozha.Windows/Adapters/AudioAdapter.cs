using NAudio.Wave;
using System.Speech.Recognition;
using System.Speech.Synthesis;

namespace Thozha.Adapters;

/// <summary>WASAPI capture/playback (NAudio, MIT) for Gemini Live PCM streams, plus offline STT/TTS
/// through Windows' on-device System.Speech engines (no network). The core's voice state decides who
/// owns the microphone; this class only performs audio I/O.</summary>
public sealed class AudioAdapter : IDisposable
{
    private WasapiCapture _cap; private BufferedWaveProvider _buf; private WasapiOut _out;
    private SpeechSynthesizer _tts; private SpeechRecognitionEngine _stt;
    public event Action<byte[]> Pcm16kChunk;     // mono 16-bit 16 kHz for Gemini Live
    public event Action<string> OfflineUtterance;
    public int OutputRate { get; set; } = 24000;

    public void StartCapture()
    {
        if (_cap != null) return;
        _cap = new WasapiCapture(); // default communications-capable endpoint; shared mode
        var fmt = _cap.WaveFormat;
        _cap.DataAvailable += (_, e) =>
        {
            if (e.BytesRecorded == 0) return;
            var pcm = ToPcm16k(e.Buffer, e.BytesRecorded, fmt);
            if (pcm.Length > 0) Pcm16kChunk?.Invoke(pcm);
        };
        _cap.StartRecording();
    }
    public void StopCapture() { try { _cap?.StopRecording(); } catch { } _cap?.Dispose(); _cap = null; }

    // Converts float/int capture frames to mono 16 kHz PCM16 with simple averaging + decimation.
    private static byte[] ToPcm16k(byte[] data, int count, WaveFormat f)
    {
        int ch = f.Channels, bps = f.BitsPerSample / 8; int frames = count / (ch * bps);
        double ratio = f.SampleRate / 16000.0; int outN = (int)(frames / ratio);
        var o = new byte[outN * 2];
        for (int i = 0; i < outN; i++)
        {
            int start = (int)(i * ratio), end = Math.Max(start + 1, (int)((i + 1) * ratio)); double acc = 0; int n = 0;
            for (int fr = start; fr < end && fr < frames; fr++)
                for (int c = 0; c < ch; c++)
                {
                    int idx = (fr * ch + c) * bps;
                    acc += f.Encoding == WaveFormatEncoding.IeeeFloat ? BitConverter.ToSingle(data, idx) : bps == 2 ? BitConverter.ToInt16(data, idx) / 32768.0 : 0; n++;
                }
            var s = (short)Math.Clamp(acc / Math.Max(1, n) * 32767, short.MinValue, short.MaxValue);
            o[i * 2] = (byte)(s & 0xFF); o[i * 2 + 1] = (byte)(s >> 8);
        }
        return o;
    }

    public void Play(byte[] pcm24k)
    {
        if (_out == null)
        {
            _buf = new BufferedWaveProvider(new WaveFormat(OutputRate, 16, 1)) { DiscardOnBufferOverflow = true, BufferDuration = TimeSpan.FromSeconds(30) };
            _out = new WasapiOut(); _out.Init(_buf); _out.Play();
        }
        _buf.AddSamples(pcm24k, 0, pcm24k.Length);
    }
    /// <summary>Barge-in: drops any queued assistant audio immediately.</summary>
    public void FlushPlayback() => _buf?.ClearBuffer();
    public bool IsPlaying => _buf != null && _buf.BufferedBytes > 0;

    // ---- offline voice (on-device only) ----
    public void Speak(string text) { _tts ??= new SpeechSynthesizer(); _tts.SpeakAsyncCancelAll(); _tts.SpeakAsync(text); }
    public void StopSpeaking() => _tts?.SpeakAsyncCancelAll();
    public void StartOfflineRecognition()
    {
        if (_stt != null) return;
        _stt = new SpeechRecognitionEngine(System.Globalization.CultureInfo.CurrentUICulture);
        _stt.LoadGrammar(new DictationGrammar()); _stt.SetInputToDefaultAudioDevice();
        _stt.SpeechRecognized += (_, e) => { if (e.Result.Confidence > 0.5) OfflineUtterance?.Invoke(e.Result.Text); };
        _stt.RecognizeAsync(RecognizeMode.Multiple);
    }
    public void StopOfflineRecognition() { try { _stt?.RecognizeAsyncCancel(); } catch { } _stt?.Dispose(); _stt = null; }
    public void Dispose() { StopCapture(); StopOfflineRecognition(); _out?.Dispose(); _tts?.Dispose(); }
}
