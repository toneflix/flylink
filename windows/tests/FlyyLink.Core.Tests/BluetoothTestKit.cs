using System.Buffers.Binary;
using System.Net;
using System.Net.Sockets;
using System.Text;
using FlyyLink.Core;

namespace FlyyLink.Core.Tests;

/// Helpers for the Bluetooth phone tests.
internal static class BluetoothTestKit
{
    public static byte[] AttributesAnswer(uint uid, (string App, string Title, string Subtitle, string Message, string Date, string Positive, string Negative) values)
    {
        var data = new List<byte> { 0 };
        var id = new byte[4];
        BinaryPrimitives.WriteUInt32LittleEndian(id, uid);
        data.AddRange(id);
        data.AddRange(Tuple(0, values.App));
        data.AddRange(Tuple(1, values.Title));
        data.AddRange(Tuple(2, values.Subtitle));
        data.AddRange(Tuple(3, values.Message));
        data.AddRange(Tuple(5, values.Date));
        data.AddRange(Tuple(6, values.Positive));
        data.AddRange(Tuple(7, values.Negative));

        return data.ToArray();
    }

    public static byte[] Tuple(byte attribute, string value)
    {
        var bytes = Encoding.UTF8.GetBytes(value);

        return [attribute, (byte)bytes.Length, (byte)(bytes.Length >> 8), .. bytes];
    }

    public static async Task Until(Func<bool> condition)
    {
        for (var i = 0; i < 200 && !condition(); i++) await Task.Delay(10);

        Assert.True(condition());
    }

    public static async Task<(Stream Client, Stream Server)> Sockets()
    {
        var listener = new TcpListener(IPAddress.Loopback, 0);
        listener.Start();
        var client = new TcpClient();
        await client.ConnectAsync(IPAddress.Loopback, ((IPEndPoint)listener.LocalEndpoint).Port);
        var server = await listener.AcceptTcpClientAsync();
        listener.Stop();

        return (client.GetStream(), server.GetStream());
    }

    /// A phone whose packets to the app are collected, read through a started `Device`.
    public static (BluetoothPhone Phone, Packets Packets) Listen()
    {
        var phone = new BluetoothPhone(Guid.NewGuid().ToString(), "iPhone");
        var packets = new Packets();
        var device = new Device(phone.Link, DeviceCertificate.Generate(DeviceIdentity.NewDeviceId()), phone.Trust) { Delegate = packets };
        packets.Device = device;
        device.Start();
        phone.Start();

        return (phone, packets);
    }

    public sealed class Packets : IDeviceDelegate
    {
        private readonly System.Threading.Channels.Channel<NetworkPacket> channel = System.Threading.Channels.Channel.CreateUnbounded<NetworkPacket>();

        public Device? Device { get; set; }

        public Task<NetworkPacket> Next() => channel.Reader.ReadAsync().AsTask().WaitAsync(TimeSpan.FromSeconds(5));

        public void DeviceReceived(Device device, NetworkPacket packet) => channel.Writer.TryWrite(packet);
    }
}
