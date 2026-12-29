using System;
using System.IO;
using System.Net.Security;
using System.Net.Sockets;
using System.Text;

// Small MQTT 3.1.1 client: connect with last will, publish with acknowledgement (QoS 1), ping. Nothing is subscribed.
public sealed class DoMqtt : IDisposable {
    TcpClient tcp;
    Stream stream;
    ushort nextId;
    DateTime lastSent;
    readonly int keepAlive;

    public DoMqtt(string host, int port, bool tls, string clientId, string user, string password, string willTopic, string willPayload, int keepAliveSeconds) {
        keepAlive = keepAliveSeconds;
        try {
            tcp = new TcpClient();
            if (!tcp.ConnectAsync(host, port).Wait(8000)) throw new IOException("No connection to " + host + ":" + port);
            tcp.ReceiveTimeout = tcp.SendTimeout = 8000;
            tcp.NoDelay = true;
            stream = tcp.GetStream();
            if (tls) {
                SslStream ssl = new SslStream(stream);
                stream = ssl;
                ssl.AuthenticateAsClient(host, null, System.Security.Authentication.SslProtocols.Tls12, true);
            }
            MemoryStream body = new MemoryStream();
            Text(body, "MQTT");
            body.WriteByte(4);
            int flags = 0x02 | 0x04 | 0x08 | 0x20;                  // clean session, will with QoS 1, retained
            bool hasUser = !string.IsNullOrEmpty(user), hasPassword = hasUser && !string.IsNullOrEmpty(password);
            if (hasUser) flags |= 0x80;
            if (hasPassword) flags |= 0x40;
            body.WriteByte((byte)flags);
            Number(body, keepAlive);
            Text(body, clientId); Text(body, willTopic); Text(body, willPayload);
            if (hasUser) Text(body, user);
            if (hasPassword) Text(body, password);
            Send(0x10, body.ToArray());
            byte[] answer = Receive(0x20);
            if (answer.Length != 2) throw new IOException("Invalid answer from the MQTT broker");
            switch (answer[1]) {
                case 0: break;
                case 2: throw new IOException("The MQTT broker rejects the client id");
                case 4: throw new UnauthorizedAccessException("MQTT user name or password is wrong");
                case 5: throw new UnauthorizedAccessException("The MQTT broker does not authorise this user");
                default: throw new IOException("The MQTT broker refuses the connection, code " + answer[1]);
            }
        } catch (AggregateException e) { Dispose(); throw new IOException(e.GetBaseException().Message, e); }
        catch { Dispose(); throw; }
    }

    static void Number(Stream s, int n) { s.WriteByte((byte)(n >> 8)); s.WriteByte((byte)n); }
    static void Text(Stream s, string t) {
        byte[] b = Encoding.UTF8.GetBytes(t);
        if (b.Length > 65535) throw new ArgumentException("Text too long for MQTT");
        Number(s, b.Length); s.Write(b, 0, b.Length);
    }

    void Send(byte type, byte[] body) {
        MemoryStream packet = new MemoryStream();
        packet.WriteByte(type);
        int n = body.Length;
        do { int digit = n % 128; n /= 128; packet.WriteByte((byte)(n > 0 ? digit | 128 : digit)); } while (n > 0);
        packet.Write(body, 0, body.Length);
        byte[] all = packet.ToArray();
        stream.Write(all, 0, all.Length); stream.Flush();
        lastSent = DateTime.UtcNow;
    }

    byte[] Exact(int count) {
        byte[] b = new byte[count];
        for (int done = 0; done < count; ) {
            int n = stream.Read(b, done, count - done);
            if (n <= 0) throw new EndOfStreamException("The MQTT broker closed the connection");
            done += n;
        }
        return b;
    }

    // Next packet of the wanted type
    byte[] Receive(int type) {
        for (int tries = 0; tries < 20; tries++) {
            int head = Exact(1)[0], length = 0;
            for (int shift = 0; ; shift += 7) {
                if (shift > 21) throw new IOException("Invalid MQTT packet");
                int digit = Exact(1)[0];
                length |= (digit & 127) << shift;
                if ((digit & 128) == 0) break;
            }
            byte[] body = Exact(length);
            if ((head & 0xF0) == type) return body;
        }
        throw new IOException("The MQTT broker does not answer");
    }

    public void Publish(string topic, string payload, bool retain) {
        if (++nextId == 0) nextId = 1;
        MemoryStream body = new MemoryStream();
        Text(body, topic); Number(body, nextId);
        byte[] data = Encoding.UTF8.GetBytes(payload);
        body.Write(data, 0, data.Length);
        Send((byte)(0x32 | (retain ? 1 : 0)), body.ToArray());
        byte[] ack = Receive(0x40);
        if (ack.Length != 2 || (ack[0] << 8 | ack[1]) != nextId) throw new IOException("Unexpected acknowledgement from the MQTT broker");
    }

    // Call often: keeps the connection open and notices when it is gone
    public void KeepAlive() {
        if ((DateTime.UtcNow - lastSent).TotalSeconds < keepAlive / 2.0) return;
        Send(0xC0, new byte[0]);
        Receive(0xD0);
    }

    // After a regular goodbye the broker does not send the last will
    public void Disconnect() {
        try { Send(0xE0, new byte[0]); } catch (IOException) { }
        Dispose();
    }

    public void Dispose() {
        if (stream != null) stream.Dispose();
        if (tcp != null) tcp.Close();
    }
}
