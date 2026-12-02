using System.Text;
using FlyyLink.Core;
using static FlyyLink.Core.Tests.BluetoothTestKit;

namespace FlyyLink.Core.Tests;

/// An iPhone over Bluetooth as a device, and its notifications over ANCS.
public class BluetoothPhoneTests
{
    [Fact]
    public async Task PhoneActsAsAPairedDevice()
    {
        var phone = new BluetoothPhone("AA:BB:CC:DD:EE:FF", "Obi's iPhone");
        var service = new Recorder();
        phone.Add(service);
        var received = new TaskCompletionSource<NetworkPacket>();
        var device = new Device(phone.Link, DeviceCertificate.Generate(DeviceIdentity.NewDeviceId()), new BondTrustStore(phone.Id, () => { }))
        {
            Delegate = new Listener(received),
        };
        device.Start();
        phone.Start();

        Assert.True(device.IsPaired);
        Assert.True(DeviceIdentity.IsValidDeviceId(phone.Id));
        Assert.Equal(BluetoothPhone.IdFor("AA:BB:CC:DD:EE:FF"), phone.Id);
        Assert.True(device.Features.Contains(PhoneFeature.Messages));
        Assert.False(device.Features.Contains(PhoneFeature.Clipboard));

        phone.Deliver(BatteryStatus.Of(80, false).ToPacket());
        Assert.Equal(80, BatteryStatus.FromPacket(await received.Task.WaitAsync(TimeSpan.FromSeconds(5)))?.Charge);

        Assert.True(device.Send(Call.Answer()));
        Assert.Equal(PacketType.CallRequest, (await service.Next.Task.WaitAsync(TimeSpan.FromSeconds(5))).Type);

        // Features the phone lacks never reach it.
        Assert.False(device.Send(new NetworkPacket(PacketType.Clipboard)));
    }

    [Fact]
    public void UnpairingForgetsTheBond()
    {
        var unpaired = 0;
        var trust = new BondTrustStore("bt_1", () => unpaired++);

        Assert.True(((ITrustStore)trust).IsTrusted("bt_1"));
        Assert.False(((ITrustStore)trust).IsTrusted("other"));

        trust.Forget("bt_1");
        trust.Forget("bt_1");

        Assert.Equal(1, unpaired);
        Assert.False(((ITrustStore)trust).IsTrusted("bt_1"));
    }

    [Fact]
    public void AncsEventsAndCommands()
    {
        var notice = Ancs.Event.Parse([0, 0x18, 4, 1, 0x2A, 0, 0, 0]);

        Assert.Equal(new Ancs.Event(Ancs.EventKind.Added, Ancs.EventFlags.PositiveAction | Ancs.EventFlags.NegativeAction, Ancs.Category.Social, 42), notice);
        Assert.Null(Ancs.Event.Parse([9, 0, 0, 0, 0, 0, 0, 0]));
        Assert.Equal(new byte[] { 2, 42, 0, 0, 0, 1 }, Ancs.PerformAction(42, positive: false));
        Assert.Equal(new byte[] { 1, (byte)'a', 0, 0 }, Ancs.GetAppName("a"));

        var command = Ancs.GetAttributes(7);
        Assert.Equal(new byte[] { 0, 7, 0, 0, 0, 0, 1, 0, 2 }, command[..9]);
    }

    [Fact]
    public void DataReaderJoinsPieces()
    {
        var reader = new AncsDataReader();
        var answer = AttributesAnswer(5, ("com.apple.MobileSMS", "Ada", "", "See you at 6", "20251201T093000", "", "Clear"));

        Assert.Empty(reader.Add(answer[..10]));
        var parsed = Assert.IsType<Ancs.Attributes>(Assert.Single(reader.Add(answer[10..])));

        Assert.Equal(5u, parsed.Uid);
        Assert.Equal("See you at 6", parsed[Ancs.Attribute.Message]);

        var app = new List<byte> { 1 };
        app.AddRange(Encoding.UTF8.GetBytes("com.apple.MobileSMS"));
        app.Add(0);
        app.AddRange(Tuple(0, "Messages"));
        Assert.Equal(new Ancs.AppName("com.apple.MobileSMS", "Messages"), Assert.Single(reader.Add(app.ToArray())));
    }

    [Fact]
    public async Task AncsNotificationsBecomePhoneNotifications()
    {
        var (phone, packets) = Listen();
        var writes = new List<byte[]>();
        var ancs = new AncsNotifications(phone, command =>
        {
            lock (writes) writes.Add(command);
            return Task.FromResult(true);
        });

        ancs.OnNotificationSource([0, 0x10, 4, 1, 5, 0, 0, 0]);
        await Until(() => writes.Count == 1);
        ancs.OnDataSource(AttributesAnswer(5, ("com.apple.MobileSMS", "Ada", "", "See you at 6", "20251201T093000", "", "Clear")));
        await Until(() => writes.Count == 2);
        Assert.Equal(Ancs.GetAppName("com.apple.MobileSMS"), writes[1]);

        var app = new List<byte> { 1 };
        app.AddRange(Encoding.UTF8.GetBytes("com.apple.MobileSMS"));
        app.Add(0);
        app.AddRange(Tuple(0, "Messages"));
        ancs.OnDataSource(app.ToArray());

        var note = PhoneNotification.FromPacket(await packets.Next());
        Assert.Equal(new PhoneNotification("5", "Messages", "Ada", "See you at 6", Ancs.ParseDate("20251201T093000")!.Value, IsClearable: true), note);

        Assert.True(ancs.Handle(NotificationRequests.Dismiss("5")));
        await Until(() => writes.Count == 3);
        Assert.Equal(Ancs.PerformAction(5, positive: false), writes[2]);

        ancs.OnNotificationSource([2, 0, 4, 1, 5, 0, 0, 0]);
        Assert.Equal("5", PhoneNotification.CancelledId(await packets.Next()));
    }

    [Fact]
    public async Task AncsRingingCallsCanBeAnswered()
    {
        var (phone, packets) = Listen();
        var writes = new List<byte[]>();
        var ancs = new AncsNotifications(phone, command =>
        {
            lock (writes) writes.Add(command);
            return Task.FromResult(true);
        });

        ancs.OnNotificationSource([0, 0x18, 1, 1, 9, 0, 0, 0]);
        await Until(() => writes.Count == 1);
        ancs.OnDataSource(AttributesAnswer(9, ("", "Ada Lovelace", "", "", "", "Answer", "Decline")));

        var ringing = Call.StateOf(await packets.Next());
        Assert.Equal(new Call.State(CallEvent.Ringing, "", "Ada Lovelace"), ringing);
        Assert.Equal("Ada Lovelace", ancs.CallerName);

        Assert.True(ancs.Handle(Call.Answer()));
        await Until(() => writes.Count == 2);
        Assert.Equal(Ancs.PerformAction(9, positive: true), writes[1]);

        ancs.OnNotificationSource([2, 0, 1, 1, 9, 0, 0, 0]);
        Assert.True(Call.StateOf(await packets.Next())?.Ended);
        Assert.False(ancs.Handle(Call.Answer()));
    }

    [Fact]
    public async Task NotificationsShowWhenTheAppNameNeverComes()
    {
        var (phone, packets) = Listen();
        var ancs = new AncsNotifications(phone, command => Task.FromResult(Ancs.AppIdentifierOf(command) is null));

        ancs.OnNotificationSource([0, 0, 4, 1, 5, 0, 0, 0]);
        await Task.Delay(50);
        ancs.OnDataSource(AttributesAnswer(5, ("com.example.chat", "Ada", "", "Hi", "", "", "")));

        var note = PhoneNotification.FromPacket(await packets.Next());
        Assert.Equal("iPhone", note?.AppName);
        Assert.Equal("Hi", note?.Text);
    }

    private sealed class Listener(TaskCompletionSource<NetworkPacket> received) : IDeviceDelegate
    {
        public void DeviceReceived(Device device, NetworkPacket packet) => received.TrySetResult(packet);
    }

    private sealed class Recorder : IBluetoothPhoneService
    {
        public TaskCompletionSource<NetworkPacket> Next { get; } = new();

        public bool Handle(NetworkPacket packet)
        {
            Next.TrySetResult(packet);
            return true;
        }
    }
}
