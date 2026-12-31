using System.IO;
using System.Diagnostics;

using Dikyo.Windows;
using NAudio.Wave;
static void Require(bool result,string name)
{
    if(!result)throw new InvalidOperationException("FAIL: "+name);
    Console.WriteLine("PASS: "+name);
}
Require(TinyRecognizer.Render([new("Hola",false),new("mundo",false),new(".",true)])=="Hola mundo.","word rendering");
VocabularyEntry[] entries=[new("Tini A SR","TinyASR"),new("tiples","Typeless")];
Require(VocabularyRules.Apply(entries,"Tini A SR y tiples.")=="TinyASR y Typeless.","dictionary correction");
Require(VocabularyRules.Apply(entries,"xTini A SRz")=="xTini A SRz","whole phrase only");
Require(VocabularyRules.SuggestCorrection("Hola Tini ASR","Hola TinyASR")?.Spelling=="TinyASR","suggest correction");
Require(VocabularyRules.SuggestCorrection("Hola mundo","El clima está lluvioso") is null,"reject unrelated changes");
Require(VocabularyRules.Hints(entries).Contains("TinyASR"),"model context");
Require(InsertionTarget.Confirm("antes","antes hola","hola"),"verify actual insertion");
Require(!InsertionTarget.Confirm("hola","hola","hola"),"do not assume unchanged field success");
var scope=CorrectionScope.Make("Antes hola después","hola");
Require(scope?.Extract("Antes hello después")=="hello","capture only inserted fragment");
Require(scope?.Extract("Changed hello después") is null,"do not track unrelated text");
using var model=new TinyRecognizer(Path.Combine(AppContext.BaseDirectory,"Models"));
model.Warm();
Require(model.Transcribe(new float[16000*2],"es")=="","silence");
foreach(var (filename,language,expected) in new[]{("spanish.wav","es","hola"),("english.wav","en","hello")})
{
    using var wav=new WaveFileReader(Path.Combine(AppContext.BaseDirectory,"Fixtures",filename));
    Require(wav.WaveFormat.SampleRate==16000&&wav.WaveFormat.Channels==1,"fixture format: "+language);
    var provider=wav.ToSampleProvider();
    float[] buffer=new float[checked((int)wav.SampleCount)];
    int count=provider.Read(buffer,0,buffer.Length);
    string result=model.Transcribe(buffer[..count],language);
    Console.WriteLine("Transcript ("+language+"): "+result);
    Require(result.Contains(expected,StringComparison.OrdinalIgnoreCase),"real native recognition: "+language);
}

var fakeOutput=new FakeOutput(0.8f);
using(var duck=new OutputDucking(()=>fakeOutput))
{
    duck.Begin(0.15f);
    Require(Math.Abs(fakeOutput.Volume-0.12f)<0.0001f,"reduce output relative to previous volume");
    duck.Begin(0.15f);
    Require(Math.Abs(fakeOutput.Volume-0.12f)<0.0001f,"avoid nested reduction");
    duck.End();
    Require(Math.Abs(fakeOutput.Volume-0.8f)<0.0001f,"restore previous output volume");
}
var manual=new FakeOutput(0.6f);
using(var duck=new OutputDucking(()=>manual))
{
    duck.Begin(0.15f);
    manual.Volume=0.42f;
    duck.End();
    Require(Math.Abs(manual.Volume-0.42f)<0.0001f,"respect manual volume change");
}
using(var duck=new OutputDucking(()=>throw new InvalidOperationException("no output")))
{
    duck.Begin(0.15f);
    duck.End();
    Require(true,"unsupported output does not prevent dictation");
}

var unexpected=new CaptureCompletion();
var captureFailure=new InvalidOperationException("microphone disconnected");
Require(unexpected.Complete(captureFailure),"unexpected capture stop is reported");
Require(ReferenceEquals(await unexpected.Task,captureFailure),"capture error is retained");
Require(!unexpected.Complete(captureFailure),"duplicate capture stop does not notify");
var requested=new CaptureCompletion();
requested.RequestStop();
Require(!requested.Complete(null) && requested.Task.IsCompletedSuccessfully,"normal stop completes without interruption");
Require(requested.Id!=unexpected.Id,"recording identity isolates stale callbacks");
var watching=new CaptureCompletion();
long now=Stopwatch.GetTimestamp();
watching.ReceivedFrames(now);
Require(!watching.MissingFrames(now+2*Stopwatch.Frequency),"normal PCM cadence");
Require(watching.MissingFrames(now+3*Stopwatch.Frequency),"missing PCM watchdog");
watching.ReceivedFrames(now+3*Stopwatch.Frequency);
Require(!watching.MissingFrames(now+4*Stopwatch.Frequency),"silent PCM buffers renew watchdog");

// Shared fixtures exercise the same public file format as the macOS tests.
byte[] DictionaryFixture(string name) => File.ReadAllBytes(Path.Combine(AppContext.BaseDirectory,"Fixtures",name));
bool RejectsDictionary(Action action)
{
    try { action(); return false; }
    catch (InvalidDataException) { return true; }
}
var portable=PortableDictionary.Decode(DictionaryFixture("dictionary-v1.json"));
Require(portable.Count==7 && portable[0].Spelling=="TinyASR" && portable[2].Spelling=="C++" && portable[4].Spelling=="Hola ☀️" && portable[5].Spelling=="𝐀𝐈" && portable[6].SpokenForm=="𝐀𝐈","shared dictionary fixture");
Require(VocabularyRules.Apply(portable,"bold AI y 𝐀𝐈 y X𝐀𝐈X y 𝐁𝐀𝐈")=="𝐀𝐈 y AI y X𝐀𝐈X y 𝐁𝐀𝐈","supplementary Unicode dictionary rules and boundaries");
var existingRule=new VocabularyEntry("TINI A SR","Mi palabra");
var merged=PortableDictionary.Merge(portable,new[]{existingRule});
Require(merged.Added==6 && merged.Skipped==1 && merged.Entries[0]==existingRule,"preserve existing dictionary rules");
byte[] portableBytes=PortableDictionary.Encode(merged.Entries);
Require(PortableDictionary.Decode(portableBytes).SequenceEqual(merged.Entries),"portable dictionary round trip");
using(var doc=System.Text.Json.JsonDocument.Parse(portableBytes))
{
    Require(doc.RootElement.EnumerateObject().Select(p=>p.Name).ToHashSet().SetEquals(new[]{"format","version","entries"}),"dictionary exports only allowed document fields");
    Require(doc.RootElement.GetProperty("entries").EnumerateArray().All(e=>e.EnumerateObject().Select(p=>p.Name).ToHashSet().SetEquals(new[]{"spokenForm","spelling"})),"dictionary exports only rule fields");
}
Require(PortableDictionary.Merge(portable,merged.Entries).Added==0,"repeated imports are idempotent");
foreach(var name in new[]{"dictionary-duplicate.json","dictionary-duplicate-greek.json","dictionary-invalid-version.json","dictionary-invalid-entry.json"})
    Require(RejectsDictionary(()=>PortableDictionary.Decode(DictionaryFixture(name))),"reject invalid fixture: "+name);
Require(PortableDictionary.Key("ᾀ")==PortableDictionary.Key("ᾈ")&&PortableDictionary.Key("ᾀ")=="ᾈ"&&PortableDictionary.Key("ß")=="ß","pinned simple Unicode uppercase alias equality");
Require(RejectsDictionary(()=>PortableDictionary.Decode(new byte[PortableDictionary.MaximumBytes+1])),"reject oversized dictionary");
Require(RejectsDictionary(()=>PortableDictionary.ValidateRule("hola",new string('a',65))),"reject overlong terms");
Require(RejectsDictionary(()=>PortableDictionary.ValidateRule("hola","hola\u2028mundo")),"reject Unicode line separators");
var fullDictionary=Enumerable.Range(0,500).Select(i=>new VocabularyEntry("T"+i,"T"+i)).ToList();
Require(RejectsDictionary(()=>PortableDictionary.Merge(new[]{new VocabularyEntry("extra","extra")},fullDictionary))&&fullDictionary.Count==500,"capacity failure leaves local dictionary untouched");
Require(PortableDictionary.Merge(new[]{new VocabularyEntry("t0","replacement")},fullDictionary).Entries.SequenceEqual(fullDictionary),"capacity allows duplicate-only import");
string dictionaryFile=Path.Combine(Path.GetTempPath(),Guid.NewGuid()+".json");
try
{
    PortableDictionary.Write(dictionaryFile,merged.Entries);
    Require(PortableDictionary.Read(dictionaryFile).SequenceEqual(merged.Entries),"portable file import and export");
}
finally { File.Delete(dictionaryFile); }

sealed class FakeOutput(float volume) : OutputDucking.IOutput
{
    public float Volume { get; set; }=volume;
    public void Dispose() { }
}
