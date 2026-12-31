using System.IO;
using System.Diagnostics;
using System.Net.Http;
using System.Text.Json;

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

Require(LightPolish.Apply("Eh, mmm, TinyASR usa 16 kHz.")=="TinyASR usa 16 kHz.","local light cleanup");
Require(LightPolish.Apply("Dijo «eh»")== "Dijo «eh»","preserve quoted words");
Require(!LocalTextModel.AcceptablePolish("30 pesos","300 pesos"),"reject changed numbers");
Require(!LocalTextModel.AcceptablePolish("Saldo -30","Saldo 30"),"reject dropped minus");
Require(!LocalTextModel.AcceptablePolish("Saldo +30","Saldo -30"),"reject changed sign");
Require(!LocalTextModel.AcceptablePolish("Saldo − 30","Saldo 30"),"reject dropped Unicode minus");
Require(LocalTextModel.AcceptablePolish("Saldo -30","El saldo es -30"),"signed number remains intact");
var paths=new List<string>();
var cloudModel=new LocalTextModel((request,token)=>{
    paths.Add(request.RequestUri!.AbsolutePath);
    return Task.FromResult((200,"{\"cloud\":{\"disabled\":false}}"));
});
try { await cloudModel.PolishAsync("Texto privado","test:latest"); throw new InvalidOperationException("cloud accepted"); }
catch(InvalidOperationException) { Require(paths.SequenceEqual(new[]{"/api/status"}),"fail closed when cloud enabled"); }
var localModel=new LocalTextModel(async (request,token)=>{
    Require(request.RequestUri!.Host=="127.0.0.1","model connection is loopback");
    switch(request.RequestUri.AbsolutePath)
    {
        case "/api/status": return (200,"{\"cloud\":{\"disabled\":true}}");
        case "/api/tags": return (200,"{\"models\":[{\"name\":\"test:latest\",\"size\":123},{\"name\":\"bad:cloud\",\"size\":100},{\"name\":\"remote:latest\",\"size\":20,\"remote_host\":\"https://example.com\"}]}");
        case "/api/chat":
            using(var content=JsonDocument.Parse(await request.Content!.ReadAsStringAsync(token)))
            {
                var messages=content.RootElement.GetProperty("messages");
                Require(messages[0].GetProperty("role").GetString()=="system","instruction separate from source");
                Require(messages[1].GetProperty("content").GetString()=="Eh, tengo 30 pesos","source preserved");
            }
            return (200,"{\"message\":{\"role\":\"assistant\",\"content\":\"Tengo 30 pesos.\"},\"done\":true,\"done_reason\":\"stop\"}");
        default: throw new InvalidOperationException("unexpected URL");
    }
});
Require((await localModel.AvailableModelsAsync()).SequenceEqual(new[]{"test:latest"}),"filter remote models");
Require(await localModel.PolishAsync("Eh, tengo 30 pesos","test:latest")=="Tengo 30 pesos.","local polishing response");

Require(AppWritingContext.StyleFor("WhatsApp.EXE",null)==WritingStyle.PersonalChat,"personal chat app category");
Require(AppWritingContext.StyleFor("ms-teams",null)==WritingStyle.WorkChat,"work chat app category");
Require(AppWritingContext.StyleFor("Outlook",null)==WritingStyle.Email,"email app category");
Require(AppWritingContext.StyleFor("Code - Insiders",null)==WritingStyle.Developer,"developer app category");
Require(AppWritingContext.StyleFor("chrome",null)==WritingStyle.General,"browser defaults to general");
Require(AppWritingContext.StyleFor(null,null)==WritingStyle.General,"missing process defaults to general");
var styleOverrides=AppWritingContext.ValidateOverrides(new Dictionary<string,string> {
    [" OUTLOOK.EXE "]="general", ["private-app"]="email", ["C:\\secret\\app.exe"]="workChat", ["unknown"]="invalid"
});
Require(styleOverrides.Count==2 && AppWritingContext.StyleFor("outlook",styleOverrides)==WritingStyle.General,
    "normalized overrides can disable builtin style");
Require(AppWritingContext.StyleFor("Private-App.EXE",styleOverrides)==WritingStyle.Email,"unknown app can use explicit override");
bool contextRead=false;
Require(AppWritingContext.Capture(false,styleOverrides,()=>{contextRead=true; return "private-app";})==WritingStyle.General && !contextRead,
    "context disabled does not read identity");
var privateStyle=AppWritingContext.Capture(true,styleOverrides,()=> "private-app");
var contextModel=new LocalTextModel(async (request,token)=>{
    switch(request.RequestUri!.AbsolutePath)
    {
        case "/api/status": return (200,"{\"cloud\":{\"disabled\":true}}");
        case "/api/tags": return (200,"{\"models\":[{\"name\":\"test:latest\",\"size\":123}]}");
        case "/api/chat":
            string body=await request.Content!.ReadAsStringAsync(token);
            Require(!body.Contains("private-app"),"app identifier is never sent");
            using(var content=JsonDocument.Parse(body))
            {
                var messages=content.RootElement.GetProperty("messages");
                Require(messages[0].GetProperty("content").GetString()==LocalTextModel.PolishInstruction+"\n"+WritingStyles.Instruction(WritingStyle.Email),"only fixed instruction appended");
                Require(messages[1].GetProperty("content").GetString()=="Tengo 30 pesos.","transcription remains separate");
            }
            return (200,"{\"message\":{\"role\":\"assistant\",\"content\":\"Tengo 300 pesos.\"},\"done\":true,\"done_reason\":\"stop\"}");
        default: throw new InvalidOperationException("unexpected URL");
    }
});
bool changedNumbersRejected=false;
try { await contextModel.PolishAsync("Tengo 30 pesos.","test:latest",style:privateStyle); }
catch(InvalidOperationException ex) when(ex.Message=="El resultado modificó datos o cambió demasiado.") { changedNumbersRejected=true; }
Require(changedNumbersRejected,"style cannot bypass numeric guard");

sealed class FakeOutput(float volume) : OutputDucking.IOutput
{
    public float Volume { get; set; }=volume;
    public void Dispose() { }
}
