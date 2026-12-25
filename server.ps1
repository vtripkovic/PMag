$ErrorActionPreference = 'Stop'

$script:Root = Split-Path -Parent $MyInvocation.MyCommand.Path
$script:DataDirectory = Join-Path $script:Root 'data'
$script:DatabasePath = Join-Path $script:DataDirectory 'warehouse.sqlite'
$script:Port = 8765
$script:Sessions = @{}
$script:SessionUsers = @{}
$script:Utf8 = New-Object System.Text.UTF8Encoding($false)

New-Item -ItemType Directory -Force -Path $script:DataDirectory | Out-Null

Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Collections.Specialized;
using System.IO;
using System.Net;
using System.Net.Security;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Security.Authentication;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using System.Web.Script.Serialization;

public static class WarehouseSqlite
{
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    private delegate int RowCallback(IntPtr context, int columnCount, IntPtr values, IntPtr names);

    [DllImport("winsqlite3.dll", CallingConvention = CallingConvention.Cdecl)]
    private static extern int sqlite3_open(IntPtr filename, out IntPtr database);

    [DllImport("winsqlite3.dll", CallingConvention = CallingConvention.Cdecl)]
    private static extern int sqlite3_exec(IntPtr database, IntPtr sql, RowCallback callback, IntPtr context, out IntPtr error);

    [DllImport("winsqlite3.dll", CallingConvention = CallingConvention.Cdecl)]
    private static extern int sqlite3_close(IntPtr database);

    [DllImport("winsqlite3.dll", CallingConvention = CallingConvention.Cdecl)]
    private static extern long sqlite3_last_insert_rowid(IntPtr database);

    private static IntPtr database;
    private static List<Dictionary<string, object>> currentRows;
    private static readonly RowCallback callback = ReadRow;

    private static IntPtr Utf8Pointer(string value)
    {
        byte[] bytes = Encoding.UTF8.GetBytes(value + "\0");
        IntPtr pointer = Marshal.AllocHGlobal(bytes.Length);
        Marshal.Copy(bytes, 0, pointer, bytes.Length);
        return pointer;
    }

    public static void Open(string filename)
    {
        IntPtr path = Utf8Pointer(filename);
        int result;
        try { result = sqlite3_open(path, out database); }
        finally { Marshal.FreeHGlobal(path); }
        if (result != 0) throw new InvalidOperationException("Ne mogu da otvorim SQLite bazu (kod " + result + ").");
        Execute("PRAGMA foreign_keys = ON; PRAGMA journal_mode = WAL; PRAGMA busy_timeout = 5000;");
    }

    private static string Utf8String(IntPtr pointer)
    {
        if (pointer == IntPtr.Zero) return null;
        int length = 0;
        while (Marshal.ReadByte(pointer, length) != 0) length++;
        byte[] bytes = new byte[length];
        Marshal.Copy(pointer, bytes, 0, length);
        return Encoding.UTF8.GetString(bytes);
    }

    private static int ReadRow(IntPtr context, int columnCount, IntPtr values, IntPtr names)
    {
        var row = new Dictionary<string, object>();
        for (int i = 0; i < columnCount; i++)
        {
            IntPtr namePointer = Marshal.ReadIntPtr(names, i * IntPtr.Size);
            IntPtr valuePointer = Marshal.ReadIntPtr(values, i * IntPtr.Size);
            row[Utf8String(namePointer)] = valuePointer == IntPtr.Zero ? null : Utf8String(valuePointer);
        }
        currentRows.Add(row);
        return 0;
    }

    public static void Execute(string sql)
    {
        IntPtr error = IntPtr.Zero;
        IntPtr statement = Utf8Pointer(sql);
        int result;
        try { result = sqlite3_exec(database, statement, null, IntPtr.Zero, out error); }
        finally { Marshal.FreeHGlobal(statement); }
        if (result != 0)
        {
            string message = Utf8String(error);
            throw new InvalidOperationException("SQLite error: " + (message ?? ("code " + result)));
        }
    }

    public static string Query(string sql)
    {
        currentRows = new List<Dictionary<string, object>>();
        IntPtr error = IntPtr.Zero;
        IntPtr statement = Utf8Pointer(sql);
        int result;
        try { result = sqlite3_exec(database, statement, callback, IntPtr.Zero, out error); }
        finally { Marshal.FreeHGlobal(statement); }
        if (result != 0)
        {
            string message = Utf8String(error);
            currentRows = null;
            throw new InvalidOperationException("SQLite error: " + (message ?? ("code " + result)));
        }
        var serializer = new JavaScriptSerializer();
        serializer.MaxJsonLength = Int32.MaxValue;
        string json = serializer.Serialize(currentRows);
        currentRows = null;
        return json;
    }

    public static long LastInsertId()
    {
        return sqlite3_last_insert_rowid(database);
    }

    public static string HashPassword(string password, string salt)
    {
        byte[] saltBytes = Convert.FromBase64String(salt);
        using (var derive = new Rfc2898DeriveBytes(password, saltBytes, 240000))
            return Convert.ToBase64String(derive.GetBytes(32));
    }

    public static bool ConstantTimeEquals(string left, string right)
    {
        byte[] a = Encoding.UTF8.GetBytes(left ?? "");
        byte[] b = Encoding.UTF8.GetBytes(right ?? "");
        if (a.Length != b.Length) return false;
        int difference = 0;
        for (int i = 0; i < a.Length; i++) difference |= a[i] ^ b[i];
        return difference == 0;
    }

    public static string NewSalt()
    {
        byte[] salt = new byte[24];
        using (var random = RandomNumberGenerator.Create()) random.GetBytes(salt);
        return Convert.ToBase64String(salt);
    }

    public static string NewToken()
    {
        byte[] token = new byte[32];
        using (var random = RandomNumberGenerator.Create()) random.GetBytes(token);
        return Convert.ToBase64String(token).TrimEnd('=').Replace('+', '-').Replace('/', '_');
    }

    public static string NewSetupCode()
    {
        byte[] value = new byte[8];
        using (var random = RandomNumberGenerator.Create()) random.GetBytes(value);
        ulong number = BitConverter.ToUInt64(value, 0) % 1000000000000UL;
        return number.ToString("D12");
    }

    public static void Close()
    {
        if (database != IntPtr.Zero)
        {
            sqlite3_close(database);
            database = IntPtr.Zero;
        }
    }
}

public sealed class LocalHttpCookie
{
    public string Value { get; set; }
}

public sealed class LocalHttpRequest
{
    public string HttpMethod { get; private set; }
    public Uri Url { get; private set; }
    public NameValueCollection Headers { get; private set; }
    public NameValueCollection QueryString { get; private set; }
    public Dictionary<string, LocalHttpCookie> Cookies { get; private set; }
    public Stream InputStream { get; private set; }
    public Encoding ContentEncoding { get { return Encoding.UTF8; } }

    internal LocalHttpRequest(Stream stream, bool isHttps)
    {
        string requestLine = ReadLine(stream, 8192);
        string[] parts = requestLine.Split(' ');
        if (parts.Length != 3 || !parts[2].StartsWith("HTTP/1."))
            throw new InvalidDataException("Invalid HTTP request line.");

        HttpMethod = parts[0].ToUpperInvariant();
        Headers = new NameValueCollection(StringComparer.OrdinalIgnoreCase);
        int headerBytes = requestLine.Length;
        while (true)
        {
            string line = ReadLine(stream, 8192);
            headerBytes += line.Length;
            if (headerBytes > 32768) throw new InvalidDataException("HTTP headers are too large.");
            if (line.Length == 0) break;
            int colon = line.IndexOf(':');
            if (colon < 1) throw new InvalidDataException("Invalid HTTP header.");
            Headers.Add(line.Substring(0, colon).Trim(), line.Substring(colon + 1).Trim());
        }

        string host = Headers["Host"];
        if (String.IsNullOrEmpty(host)) throw new InvalidDataException("The Host header is required.");
        Url = new Uri((isHttps ? "https://" : "http://") + host + parts[1], UriKind.Absolute);
        QueryString = ParseQuery(Url.Query);
        Cookies = ParseCookies(Headers["Cookie"]);

        if (!String.IsNullOrEmpty(Headers["Transfer-Encoding"]))
            throw new InvalidDataException("Transfer-encoded request bodies are not supported.");
        int contentLength = 0;
        if (!Int32.TryParse(Headers["Content-Length"] ?? "0", out contentLength) || contentLength < 0 || contentLength > 1048576)
            throw new InvalidDataException("Invalid HTTP content length.");
        var body = new MemoryStream(contentLength);
        byte[] buffer = new byte[8192];
        int remaining = contentLength;
        while (remaining > 0)
        {
            int read = stream.Read(buffer, 0, Math.Min(buffer.Length, remaining));
            if (read == 0) throw new EndOfStreamException("Incomplete HTTP request body.");
            body.Write(buffer, 0, read);
            remaining -= read;
        }
        body.Position = 0;
        InputStream = body;
    }

    private static string ReadLine(Stream stream, int maximumLength)
    {
        var bytes = new List<byte>();
        while (bytes.Count <= maximumLength)
        {
            int value = stream.ReadByte();
            if (value < 0) throw new EndOfStreamException("Incomplete HTTP request.");
            if (value == 10)
            {
                if (bytes.Count > 0 && bytes[bytes.Count - 1] == 13) bytes.RemoveAt(bytes.Count - 1);
                return Encoding.ASCII.GetString(bytes.ToArray());
            }
            bytes.Add((byte)value);
        }
        throw new InvalidDataException("HTTP line is too long.");
    }

    private static NameValueCollection ParseQuery(string query)
    {
        var values = new NameValueCollection(StringComparer.OrdinalIgnoreCase);
        foreach (string part in query.TrimStart('?').Split('&'))
        {
            if (part.Length == 0) continue;
            int equals = part.IndexOf('=');
            string key = equals < 0 ? part : part.Substring(0, equals);
            string value = equals < 0 ? "" : part.Substring(equals + 1);
            values.Add(Uri.UnescapeDataString(key.Replace('+', ' ')), Uri.UnescapeDataString(value.Replace('+', ' ')));
        }
        return values;
    }

    private static Dictionary<string, LocalHttpCookie> ParseCookies(string header)
    {
        var cookies = new Dictionary<string, LocalHttpCookie>(StringComparer.OrdinalIgnoreCase);
        if (String.IsNullOrEmpty(header)) return cookies;
        foreach (string part in header.Split(';'))
        {
            int equals = part.IndexOf('=');
            if (equals < 1) continue;
            cookies[part.Substring(0, equals).Trim()] = new LocalHttpCookie { Value = part.Substring(equals + 1).Trim() };
        }
        return cookies;
    }
}

public sealed class LocalHttpResponse
{
    private readonly TcpClient client;
    private readonly Stream stream;
    public int StatusCode { get; set; }
    public string ContentType { get; set; }
    public long ContentLength64 { get; set; }
    public NameValueCollection Headers { get; private set; }
    public MemoryStream OutputStream { get; private set; }

    internal LocalHttpResponse(TcpClient acceptedClient, Stream responseStream)
    {
        client = acceptedClient;
        stream = responseStream;
        StatusCode = 200;
        Headers = new NameValueCollection(StringComparer.OrdinalIgnoreCase);
        OutputStream = new MemoryStream();
    }

    public void Close()
    {
        if (client == null || !client.Connected) return;
        string reason = StatusCode == 200 ? "OK" : StatusCode == 201 ? "Created" :
            StatusCode == 308 ? "Permanent Redirect" :
            StatusCode == 400 ? "Bad Request" : StatusCode == 401 ? "Unauthorized" :
            StatusCode == 404 ? "Not Found" : StatusCode == 405 ? "Method Not Allowed" : "Internal Server Error";
        var header = new StringBuilder();
        header.Append("HTTP/1.1 ").Append(StatusCode).Append(' ').Append(reason).Append("\r\n");
        header.Append("Content-Type: ").Append(ContentType ?? "application/octet-stream").Append("\r\n");
        header.Append("Content-Length: ").Append(OutputStream.Length).Append("\r\n");
        header.Append("Connection: close\r\n");
        foreach (string name in Headers.AllKeys)
        {
            if (name.Equals("Content-Type", StringComparison.OrdinalIgnoreCase) ||
                name.Equals("Content-Length", StringComparison.OrdinalIgnoreCase) ||
                name.Equals("Connection", StringComparison.OrdinalIgnoreCase)) continue;
            string value = Headers[name];
            if (value != null && value.IndexOfAny(new[] { '\r', '\n' }) >= 0)
                throw new InvalidDataException("Invalid response header value.");
            header.Append(name).Append(": ").Append(value).Append("\r\n");
        }
        header.Append("\r\n");
        byte[] headerBytes = Encoding.ASCII.GetBytes(header.ToString());
        stream.Write(headerBytes, 0, headerBytes.Length);
        OutputStream.Position = 0;
        OutputStream.CopyTo(stream);
        stream.Flush();
        OutputStream.Dispose();
        stream.Dispose();
        client.Close();
    }
}

public sealed class LocalHttpContext
{
    public LocalHttpRequest Request { get; private set; }
    public LocalHttpResponse Response { get; private set; }

    internal LocalHttpContext(TcpClient client, Stream stream, bool isHttps)
    {
        Request = new LocalHttpRequest(stream, isHttps);
        Response = new LocalHttpResponse(client, stream);
    }
}

public sealed class LocalHttpServer
{
    private readonly TcpListener listener;
    private readonly X509Certificate2 certificate;
    public bool IsListening { get; private set; }

    public LocalHttpServer(int port, X509Certificate2 serverCertificate)
    {
        listener = new TcpListener(IPAddress.Any, port);
        certificate = serverCertificate;
    }

    public void Start()
    {
        listener.Start(100);
        IsListening = true;
    }

    public LocalHttpContext GetContext()
    {
        while (IsListening)
        {
            TcpClient client = listener.AcceptTcpClient();
            client.ReceiveTimeout = 15000;
            client.SendTimeout = 15000;
            bool isHttps = false;
            try
            {
                byte[] firstByte = new byte[1];
                int received = client.Client.Receive(firstByte, 0, 1, SocketFlags.Peek);
                if (received == 0) throw new EndOfStreamException("Empty connection.");
                isHttps = firstByte[0] == 0x16;
                Stream stream = client.GetStream();
                if (isHttps)
                {
                    var secureStream = new SslStream(stream, false);
                    secureStream.AuthenticateAsServer(certificate, false, SslProtocols.Tls12, false);
                    stream = secureStream;
                }
                return new LocalHttpContext(client, stream, isHttps);
            }
            catch (Exception exception)
            {
                Console.WriteLine("Rejected malformed HTTP request: " + exception.Message);
                try
                {
                    if (!isHttps)
                    {
                        byte[] response = Encoding.ASCII.GetBytes("HTTP/1.1 400 Bad Request\r\nConnection: close\r\nContent-Length: 0\r\n\r\n");
                        client.GetStream().Write(response, 0, response.Length);
                    }
                }
                catch (IOException) { }
                client.Close();
            }
        }
        throw new InvalidOperationException("The local server has stopped.");
    }

    public void Stop()
    {
        IsListening = false;
        listener.Stop();
    }

    public void Close()
    {
        Stop();
    }
}
'@ -ReferencedAssemblies @('System.Web.Extensions.dll', 'System.dll', 'System.Security.dll')

function Get-LanIPv4Addresses {
    return @(
        [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces() |
            Where-Object { $_.OperationalStatus -eq 'Up' } |
            ForEach-Object { $_.GetIPProperties().UnicastAddresses } |
            Where-Object {
                $_.Address.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork -and
                $_.Address.ToString() -notlike '127.*'
            } |
            ForEach-Object { $_.Address.ToString() } |
            Sort-Object -Unique
    )
}

function Get-WarehouseServerCertificate {
    $script:NetworkAddresses = Get-LanIPv4Addresses
    $caSubject = 'CN=Magacin Local Network Root CA'
    $caCandidates = Get-ChildItem Cert:\CurrentUser\My | Where-Object {
        $_.Subject -eq $caSubject -and
        $_.HasPrivateKey -and
        $_.NotAfter -gt (Get-Date).AddDays(30) -and
        @($_.Extensions | Where-Object {
            $_.Oid.Value -eq '2.5.29.19' -and $_.CertificateAuthority
        }).Count -gt 0
    } | Sort-Object NotAfter -Descending

    $ca = $caCandidates | Select-Object -First 1
    if (-not $ca) {
        $ca = New-SelfSignedCertificate -Type Custom -Subject $caSubject `
            -CertStoreLocation 'Cert:\CurrentUser\My' -KeyAlgorithm RSA -KeyLength 3072 `
            -KeyExportPolicy NonExportable -KeyUsage CertSign,CrlSign `
            -NotAfter (Get-Date).AddYears(10) `
            -TextExtension @('2.5.29.19={critical}{text}ca=true&pathlength=0')
    }

    $caPath = Join-Path $script:DataDirectory 'magacin-ca.cer'
    Export-Certificate -Cert $ca -FilePath $caPath -Type CERT -Force | Out-Null
    $trustedRoot = Get-ChildItem Cert:\CurrentUser\Root | Where-Object { $_.Thumbprint -eq $ca.Thumbprint }
    if (-not $trustedRoot) {
        Import-Certificate -FilePath $caPath -CertStoreLocation Cert:\CurrentUser\Root | Out-Null
    }

    $sanValues = @('DNS=localhost', "DNS=$env:COMPUTERNAME") + @($script:NetworkAddresses | ForEach-Object { "IPAddress=$_" })
    $sanExtension = '2.5.29.17={text}' + ($sanValues -join '&')
    $serverSubject = 'CN=Magacin Warehouse Server'
    $validCertificates = Get-ChildItem Cert:\CurrentUser\My | Where-Object {
        if ($_.Subject -ne $serverSubject -or $_.Issuer -ne $ca.Subject -or
            -not $_.HasPrivateKey -or $_.NotAfter -le (Get-Date).AddDays(30)) { return $false }
        $existingSan = $_.Extensions | Where-Object { $_.Oid.Value -eq '2.5.29.17' } | Select-Object -First 1
        if (-not $existingSan) { return $false }
        $existingSanText = $existingSan.Format($false)
        foreach ($address in $script:NetworkAddresses) {
            if (-not $existingSanText.Contains($address)) { return $false }
        }
        return $true
    } | Sort-Object NotAfter -Descending

    $serverCertificate = $validCertificates | Select-Object -First 1
    if (-not $serverCertificate) {
        $serverCertificate = New-SelfSignedCertificate -Type Custom -Subject $serverSubject `
            -CertStoreLocation 'Cert:\CurrentUser\My' -Signer $ca -KeyAlgorithm RSA -KeyLength 2048 `
            -KeyExportPolicy NonExportable -KeyUsage DigitalSignature,KeyEncipherment `
            -NotAfter (Get-Date).AddDays(397) `
            -TextExtension @(
                $sanExtension,
                '2.5.29.19={text}ca=false',
                '2.5.29.37={text}1.3.6.1.5.5.7.3.1'
            )
    }

    Get-ChildItem Cert:\CurrentUser\My | Where-Object {
        $_.Subject -eq $serverSubject -and $_.Issuer -eq $ca.Subject -and
        $_.Thumbprint -ne $serverCertificate.Thumbprint
    } | ForEach-Object {
        Remove-Item -LiteralPath "Cert:\CurrentUser\My\$($_.Thumbprint)"
    }
    return $serverCertificate
}

$script:HttpsCertificate = Get-WarehouseServerCertificate
$script:SetupCode = [WarehouseSqlite]::NewSetupCode()
[WarehouseSqlite]::Open($script:DatabasePath)
[WarehouseSqlite]::Execute(@'
CREATE TABLE IF NOT EXISTS administrators (
    id INTEGER PRIMARY KEY CHECK (id = 1),
    username TEXT NOT NULL UNIQUE,
    password_salt TEXT NOT NULL,
    password_hash TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS users (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    username TEXT NOT NULL COLLATE NOCASE UNIQUE,
    password_salt TEXT NOT NULL,
    password_hash TEXT NOT NULL,
    active INTEGER NOT NULL DEFAULT 1 CHECK (active IN (0, 1)),
    created_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS warehouses (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    name TEXT NOT NULL COLLATE NOCASE UNIQUE,
    created_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS categories (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    name TEXT NOT NULL COLLATE NOCASE UNIQUE
);
CREATE TABLE IF NOT EXISTS items (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    warehouse_id INTEGER NOT NULL REFERENCES warehouses(id),
    category_id INTEGER REFERENCES categories(id),
    sku TEXT NOT NULL COLLATE NOCASE UNIQUE,
    description TEXT NOT NULL,
    unit TEXT NOT NULL DEFAULT 'kom' CHECK (unit IN ('kom', 'm', 'kg', 'g', 'l')),
    minimum_stock REAL NOT NULL DEFAULT 0 CHECK (minimum_stock >= 0),
    row_code TEXT NOT NULL DEFAULT '',
    shelf_code TEXT NOT NULL DEFAULT '',
    level_code TEXT NOT NULL DEFAULT '',
    created_at TEXT NOT NULL,
    is_deleted INTEGER NOT NULL DEFAULT 0 CHECK (is_deleted IN (0, 1))
);
CREATE TABLE IF NOT EXISTS orders (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    warehouse_id INTEGER NOT NULL REFERENCES warehouses(id),
    work_order_number TEXT NOT NULL DEFAULT '',
    created_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS order_lines (
    order_id INTEGER NOT NULL REFERENCES orders(id),
    item_id INTEGER NOT NULL REFERENCES items(id),
    quantity REAL NOT NULL CHECK (quantity > 0),
    PRIMARY KEY (order_id, item_id)
);
CREATE TABLE IF NOT EXISTS purchase_orders (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    order_number TEXT NOT NULL,
    created_by TEXT NOT NULL,
    created_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS purchase_order_lines (
    order_id INTEGER NOT NULL REFERENCES purchase_orders(id),
    item_id INTEGER NOT NULL REFERENCES items(id),
    sku TEXT NOT NULL,
    description TEXT NOT NULL,
    unit TEXT NOT NULL,
    warehouse_name TEXT NOT NULL,
    location TEXT NOT NULL DEFAULT '',
    quantity REAL NOT NULL CHECK (quantity > 0),
    PRIMARY KEY (order_id, item_id)
);
CREATE TABLE IF NOT EXISTS requisitions (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    work_order_number TEXT NOT NULL,
    created_by TEXT NOT NULL,
    status TEXT NOT NULL DEFAULT 'PENDING' CHECK (status IN ('PENDING', 'READY', 'HANDED_OVER')),
    created_at TEXT NOT NULL,
    ready_at TEXT,
    ready_by TEXT,
    handed_over_at TEXT,
    handed_over_by TEXT
);
CREATE TABLE IF NOT EXISTS requisition_lines (
    requisition_id INTEGER NOT NULL REFERENCES requisitions(id),
    item_id INTEGER NOT NULL REFERENCES items(id),
    quantity REAL NOT NULL CHECK (quantity > 0),
    PRIMARY KEY (requisition_id, item_id)
);
CREATE TABLE IF NOT EXISTS movements (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    warehouse_id INTEGER NOT NULL REFERENCES warehouses(id),
    item_id INTEGER NOT NULL REFERENCES items(id),
    kind TEXT NOT NULL CHECK (kind IN ('IN', 'OUT')),
    quantity REAL NOT NULL CHECK (quantity > 0),
    note TEXT NOT NULL DEFAULT '',
    order_id INTEGER REFERENCES orders(id),
    created_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS tools (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    sku TEXT NOT NULL COLLATE NOCASE UNIQUE,
    name TEXT NOT NULL,
    is_deleted INTEGER NOT NULL DEFAULT 0 CHECK (is_deleted IN (0, 1)),
    created_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS tool_stock (
    tool_id INTEGER NOT NULL REFERENCES tools(id),
    warehouse_id INTEGER NOT NULL REFERENCES warehouses(id),
    quantity INTEGER NOT NULL DEFAULT 0 CHECK (quantity >= 0),
    PRIMARY KEY (tool_id, warehouse_id)
);
CREATE TABLE IF NOT EXISTS tool_issues (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    recipient TEXT NOT NULL,
    location TEXT NOT NULL,
    job TEXT NOT NULL,
    work_order_number TEXT NOT NULL,
    created_by TEXT NOT NULL,
    created_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS tool_issue_lines (
    issue_id INTEGER NOT NULL REFERENCES tool_issues(id),
    tool_id INTEGER NOT NULL REFERENCES tools(id),
    quantity INTEGER NOT NULL CHECK (quantity > 0),
    outstanding_quantity INTEGER NOT NULL CHECK (outstanding_quantity >= 0),
    PRIMARY KEY (issue_id, tool_id)
);
CREATE TABLE IF NOT EXISTS tool_movements (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    tool_id INTEGER NOT NULL REFERENCES tools(id),
    source_warehouse_id INTEGER REFERENCES warehouses(id),
    destination_warehouse_id INTEGER REFERENCES warehouses(id),
    issue_id INTEGER REFERENCES tool_issues(id),
    kind TEXT NOT NULL CHECK (kind IN ('ISSUE', 'RETURN', 'DEFECTIVE', 'ADD')),
    quantity INTEGER NOT NULL CHECK (quantity > 0),
    note TEXT NOT NULL DEFAULT '',
    created_by TEXT NOT NULL,
    created_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_items_warehouse ON items(warehouse_id);
CREATE INDEX IF NOT EXISTS idx_movements_warehouse_date ON movements(warehouse_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_tool_movements_date ON tool_movements(created_at DESC);
CREATE INDEX IF NOT EXISTS idx_requisitions_created_by ON requisitions(created_by, id DESC);
'@)

function Get-SqlValue([AllowNull()][object]$Value) {
    if ($null -eq $Value) { return 'NULL' }
    return "'" + ([string]$Value).Replace("'", "''") + "'"
}

function Get-QueryRows([string]$Sql) {
    $result = ConvertFrom-Json -InputObject ([WarehouseSqlite]::Query($Sql))
    return ,@($result)
}

$orderColumns = Get-QueryRows 'PRAGMA table_info(orders)'
if (@($orderColumns | Where-Object { $_.name -eq 'work_order_number' }).Count -eq 0) {
    [WarehouseSqlite]::Execute("ALTER TABLE orders ADD COLUMN work_order_number TEXT NOT NULL DEFAULT '';")
}
if (@($orderColumns | Where-Object { $_.name -eq 'created_by' }).Count -eq 0) {
    [WarehouseSqlite]::Execute("ALTER TABLE orders ADD COLUMN created_by TEXT NOT NULL DEFAULT 'admin';")
}
if (@($orderColumns | Where-Object { $_.name -eq 'is_read' }).Count -eq 0) {
    [WarehouseSqlite]::Execute("ALTER TABLE orders ADD COLUMN is_read INTEGER NOT NULL DEFAULT 1 CHECK (is_read IN (0, 1));")
}
$itemColumns = Get-QueryRows 'PRAGMA table_info(items)'
if (@($itemColumns | Where-Object { $_.name -eq 'is_deleted' }).Count -eq 0) {
    [WarehouseSqlite]::Execute("ALTER TABLE items ADD COLUMN is_deleted INTEGER NOT NULL DEFAULT 0 CHECK (is_deleted IN (0, 1));")
}
if (@($itemColumns | Where-Object { $_.name -eq 'unit' }).Count -eq 0) {
    [WarehouseSqlite]::Execute("ALTER TABLE items ADD COLUMN unit TEXT NOT NULL DEFAULT 'kom' CHECK (unit IN ('kom', 'm', 'kg', 'g', 'l'));")
}
if (@($itemColumns | Where-Object { $_.name -eq 'minimum_stock' }).Count -eq 0) {
    [WarehouseSqlite]::Execute('ALTER TABLE items ADD COLUMN minimum_stock REAL NOT NULL DEFAULT 0 CHECK (minimum_stock >= 0);')
}
$toolColumns = Get-QueryRows 'PRAGMA table_info(tools)'
if (@($toolColumns | Where-Object { $_.name -eq 'is_deleted' }).Count -eq 0) {
    [WarehouseSqlite]::Execute("ALTER TABLE tools ADD COLUMN is_deleted INTEGER NOT NULL DEFAULT 0 CHECK (is_deleted IN (0, 1));")
}
$requisitionColumns = Get-QueryRows 'PRAGMA table_info(requisitions)'
if (@($requisitionColumns | Where-Object { $_.name -eq 'cancelled_at' }).Count -eq 0) {
    [WarehouseSqlite]::Execute('ALTER TABLE requisitions ADD COLUMN cancelled_at TEXT;')
}
if (@($requisitionColumns | Where-Object { $_.name -eq 'cancelled_by' }).Count -eq 0) {
    [WarehouseSqlite]::Execute('ALTER TABLE requisitions ADD COLUMN cancelled_by TEXT;')
}
$requisitionLineColumns = Get-QueryRows 'PRAGMA table_info(requisition_lines)'
if (@($requisitionLineColumns | Where-Object { $_.name -eq 'cancelled_at' }).Count -eq 0) {
    [WarehouseSqlite]::Execute('ALTER TABLE requisition_lines ADD COLUMN cancelled_at TEXT;')
}
if (@($requisitionLineColumns | Where-Object { $_.name -eq 'cancelled_by' }).Count -eq 0) {
    [WarehouseSqlite]::Execute('ALTER TABLE requisition_lines ADD COLUMN cancelled_by TEXT;')
}

function Get-RequestBody($Request) {
    $reader = New-Object System.IO.StreamReader($Request.InputStream, $Request.ContentEncoding)
    try {
        $text = $reader.ReadToEnd()
    }
    finally {
        $reader.Dispose()
    }
    if ([string]::IsNullOrWhiteSpace($text)) { return @{} }
    return ConvertFrom-Json -InputObject $text
}

function Write-Response($Response, [int]$StatusCode, [byte[]]$Bytes, [string]$ContentType) {
    $Response.StatusCode = $StatusCode
    $Response.ContentType = $ContentType
    $Response.Headers['X-Content-Type-Options'] = 'nosniff'
    $Response.Headers['Cache-Control'] = 'no-store'
    $Response.ContentLength64 = $Bytes.Length
    if ($Bytes.Length -gt 0) { $Response.OutputStream.Write($Bytes, 0, $Bytes.Length) }
    $Response.Close()
}

function Write-Json($Response, [int]$StatusCode, [object]$Body) {
    $json = ConvertTo-Json -InputObject $Body -Depth 10 -Compress
    Write-Response $Response $StatusCode $script:Utf8.GetBytes($json) 'application/json; charset=utf-8'
}

function Get-BodyNumber($Body, [string]$Name, [int]$Minimum = 1) {
    $value = 0
    if (-not [int]::TryParse([string]$Body.$Name, [ref]$value) -or $value -lt $Minimum) {
        throw [System.ArgumentException]::new("$Name mora biti ceo broj najmanje $Minimum.")
    }
    return $value
}

function Get-BodyQuantity($Body, [string]$Name, [decimal]$Minimum = 0.1, [string]$Unit = '') {
    $value = [decimal]0
    $valueText = [Convert]::ToString($Body.$Name, [Globalization.CultureInfo]::InvariantCulture)
    if (-not [decimal]::TryParse($valueText, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$value)) {
        throw [System.ArgumentException]::new("$Name mora biti ispravna brojčana vrednost.")
    }
    if ($value -lt $Minimum -or ($Unit -eq 'kom' -and [decimal]::Truncate($value) -ne $value) -or ($Unit -ne 'kom' -and [decimal]::Round($value, 1) -ne $value)) {
        $precisionRule = if ($Unit -eq 'kom') { 'mora biti ceo broj' } else { 'može imati najviše jednu decimalu' }
        throw [System.ArgumentException]::new("$Name mora biti najmanje $Minimum i $precisionRule.")
    }
    return $value
}

function ConvertTo-StockDecimal([AllowNull()][object]$Value) {
    $number = [decimal]0
    $text = [Convert]::ToString($Value, [Globalization.CultureInfo]::InvariantCulture)
    if (-not [decimal]::TryParse($text, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$number)) {
        throw [System.InvalidOperationException]::new('Vrednost količine u bazi nije ispravna.')
    }
    return $number
}

function Get-SqlNumber([decimal]$Value) {
    return $Value.ToString([Globalization.CultureInfo]::InvariantCulture)
}

function Get-SessionToken($Request) {
    $cookie = $Request.Cookies['wh_session']
    if ($null -eq $cookie) { return $null }
    return $cookie.Value
}

function Test-Session($Request) {
    $token = Get-SessionToken $Request
    if (-not $token -or -not $script:Sessions.ContainsKey($token)) { return $false }
    if ($script:Sessions[$token] -lt [DateTimeOffset]::UtcNow) {
        $script:Sessions.Remove($token)
        $script:SessionUsers.Remove($token)
        return $false
    }
    $script:Sessions[$token] = [DateTimeOffset]::UtcNow.AddHours(12)
    return $true
}

function Get-CurrentSessionUser($Request) {
    $token = Get-SessionToken $Request
    return $script:SessionUsers[$token]
}

function Test-AdminSession($Request) {
    $sessionUser = Get-CurrentSessionUser $Request
    return $null -ne $sessionUser -and [string]$sessionUser.role -eq 'admin'
}

function Set-SessionCookie($Response, [string]$Token, [bool]$Secure, [bool]$Expired = $false) {
    if ($Expired) {
        $secureFlag = if ($Secure) { '; Secure' } else { '' }
        $Response.Headers.Add('Set-Cookie', "wh_session=; Path=/; HttpOnly; SameSite=Lax$secureFlag; Expires=Thu, 01 Jan 1970 00:00:00 GMT")
    }
    else {
        $secureFlag = if ($Secure) { '; Secure' } else { '' }
        $Response.Headers.Add('Set-Cookie', "wh_session=$Token; Path=/; HttpOnly; SameSite=Lax$secureFlag; Max-Age=43200")
    }
}

function Get-StockSql([string]$WarehouseClause = '', [switch]$IncludeWarehouse) {
    $itemFilter = if ($WarehouseClause) {
        $WarehouseClause -replace '^WHERE\s+', 'WHERE i.is_deleted = 0 AND '
    }
    else {
        'WHERE i.is_deleted = 0'
    }
    $warehouseSelect = if ($IncludeWarehouse) { 'w.name AS warehouse,' } else { '' }
    $warehouseJoin = if ($IncludeWarehouse) { 'JOIN warehouses w ON w.id = i.warehouse_id' } else { '' }
    return @"
SELECT $warehouseSelect i.id, i.warehouse_id, i.category_id, COALESCE(c.name, '') AS category,
       i.sku, i.description, i.unit, i.minimum_stock, i.row_code, i.shelf_code, i.level_code, i.created_at,
       ROUND(COALESCE(SUM(CASE WHEN m.kind = 'IN' THEN m.quantity WHEN m.kind = 'OUT' THEN -m.quantity ELSE 0 END), 0), 1) AS stock
FROM items i
$warehouseJoin
LEFT JOIN categories c ON c.id = i.category_id
LEFT JOIN movements m ON m.item_id = i.id
$itemFilter
GROUP BY i.id
ORDER BY c.name COLLATE NOCASE, i.sku COLLATE NOCASE
"@
}

function Get-CsvCell([object]$Value, [bool]$Text = $false) {
    $textValue = [string]$Value
    if ($Text -and $textValue -match '^\s*[=+\-@]') { $textValue = "'" + $textValue }
    return '"' + $textValue.Replace('"', '""') + '"'
}

function Write-Csv($Response, [string]$FileName, [string[]]$Headers, [object[]]$Rows, [string[]]$TextColumns) {
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add(($Headers | ForEach-Object { Get-CsvCell $_ $false }) -join ',')
    foreach ($row in $Rows) {
        $cells = New-Object System.Collections.Generic.List[string]
        foreach ($header in $Headers) {
            $value = $row.$header
            $cells.Add((Get-CsvCell $value ($TextColumns -contains $header)))
        }
        $lines.Add(($cells -join ','))
    }
    $content = [string]::Join("`r`n", $lines)
    $bytes = New-Object byte[] ($script:Utf8.GetPreamble().Length + $script:Utf8.GetByteCount($content))
    $preamble = $script:Utf8.GetPreamble()
    [Array]::Copy($preamble, 0, $bytes, 0, $preamble.Length)
    [Array]::Copy($script:Utf8.GetBytes($content), 0, $bytes, $preamble.Length, $bytes.Length - $preamble.Length)
    $Response.Headers['Content-Disposition'] = "attachment; filename=`"$FileName`""
    Write-Response $Response 200 $bytes 'text/csv; charset=utf-8'
}

function Get-WarehouseId($Request) {
    $id = 0
    if (-not [int]::TryParse($Request.QueryString['warehouseId'], [ref]$id) -or $id -lt 1) {
        throw [System.ArgumentException]::new('Izaberi magacin.')
    }
    return $id
}

function Invoke-Api($Context) {
    $request = $Context.Request
    $response = $Context.Response
    $method = $request.HttpMethod
    $path = $request.Url.AbsolutePath
    $body = $null

    if ($method -eq 'GET' -and $path -eq '/api/status') {
        $admins = Get-QueryRows 'SELECT COUNT(*) AS count FROM administrators'
        Write-Json $response 200 @{ setupRequired = ([int]$admins[0].count -eq 0) }
        return
    }

    if ($method -eq 'POST' -and $path -eq '/api/setup') {
        $body = Get-RequestBody $request
        $admins = Get-QueryRows 'SELECT COUNT(*) AS count FROM administrators'
        if ([int]$admins[0].count -gt 0) { throw [System.ArgumentException]::new('An administrator is already configured.') }
        if (-not [WarehouseSqlite]::ConstantTimeEquals([string]$body.setupCode, $script:SetupCode)) {
            throw [System.ArgumentException]::new('The one-time setup code is incorrect. Check the PowerShell server window.')
        }
        $username = ([string]$body.username).Trim()
        $password = [string]$body.password
        if ($username.Length -lt 3 -or $username.Length -gt 40) { throw [System.ArgumentException]::new('Username must be 3 to 40 characters long.') }
        if ($password.Length -lt 10) { throw [System.ArgumentException]::new('Password must contain at least 10 characters.') }
        $salt = [WarehouseSqlite]::NewSalt()
        $hash = [WarehouseSqlite]::HashPassword($password, $salt)
        [WarehouseSqlite]::Execute("INSERT INTO administrators (id, username, password_salt, password_hash) VALUES (1, $(Get-SqlValue $username), $(Get-SqlValue $salt), $(Get-SqlValue $hash));")
        $token = [WarehouseSqlite]::NewToken()
        $script:Sessions[$token] = [DateTimeOffset]::UtcNow.AddHours(12)
        $script:SessionUsers[$token] = @{ username = $username; role = 'admin' }
        Set-SessionCookie $response $token ($request.Url.Scheme -eq 'https')
        Write-Json $response 201 @{ ok = $true }
        return
    }

    if ($method -eq 'POST' -and $path -eq '/api/login') {
        $body = Get-RequestBody $request
        $username = ([string]$body.username).Trim()
        $admin = Get-QueryRows "SELECT username, password_salt, password_hash FROM administrators WHERE username = $(Get-SqlValue $username)"
        $role = 'admin'
        $user = $admin
        if ($admin.Count -ne 1) {
            $role = 'user'
            $user = Get-QueryRows "SELECT username, password_salt, password_hash, active FROM users WHERE username = $(Get-SqlValue $username)"
            if ($user.Count -eq 1 -and [int]$user[0].active -eq 0) { $user = @() }
        }
        if ($user.Count -ne 1) { throw [System.ArgumentException]::new('Incorrect username or password.') }
        $hash = [WarehouseSqlite]::HashPassword([string]$body.password, [string]$user[0].password_salt)
        if (-not [WarehouseSqlite]::ConstantTimeEquals($hash, [string]$user[0].password_hash)) {
            throw [System.ArgumentException]::new('Incorrect username or password.')
        }
        $token = [WarehouseSqlite]::NewToken()
        $script:Sessions[$token] = [DateTimeOffset]::UtcNow.AddHours(12)
        $script:SessionUsers[$token] = @{ username = [string]$user[0].username; role = $role }
        Set-SessionCookie $response $token ($request.Url.Scheme -eq 'https')
        Write-Json $response 200 @{ ok = $true }
        return
    }

    if ($path -notlike '/api/*') {
        Write-Json $response 404 @{ error = 'Page not found.' }
        return
    }

    if ($method -eq 'POST' -and $request.Headers['Origin']) {
        $origin = [Uri]$request.Headers['Origin']
        if ($origin.Authority -ne $request.Url.Authority) { throw [System.ArgumentException]::new('Zahtev sa ovog izvora nije dozvoljen.') }
    }

    if ($method -eq 'POST' -and $path -eq '/api/logout') {
        $token = Get-SessionToken $request
        if ($token) {
            $script:Sessions.Remove($token)
            $script:SessionUsers.Remove($token)
        }
        Set-SessionCookie $response '' ($request.Url.Scheme -eq 'https') $true
        Write-Json $response 200 @{ ok = $true }
        return
    }

    if (-not (Test-Session $request)) {
        Write-Json $response 401 @{ error = 'Sesija je istekla. Prijavite se ponovo.' }
        return
    }

    if ($method -eq 'GET' -and $path -eq '/api/data') {
        $warehouses = Get-QueryRows "SELECT w.id, w.name, w.created_at, (SELECT COUNT(*) FROM items i WHERE i.warehouse_id = w.id) AS item_count, (SELECT COUNT(*) FROM orders o WHERE o.warehouse_id = w.id) AS order_count, (SELECT COUNT(*) FROM orders o WHERE o.warehouse_id = w.id) + (SELECT COUNT(*) FROM movements m WHERE m.warehouse_id = w.id) + (SELECT COUNT(*) FROM items i WHERE i.warehouse_id = w.id AND (EXISTS (SELECT 1 FROM movements m WHERE m.item_id = i.id) OR EXISTS (SELECT 1 FROM order_lines ol WHERE ol.item_id = i.id) OR EXISTS (SELECT 1 FROM requisition_lines rl WHERE rl.item_id = i.id))) + (SELECT COUNT(*) FROM requisition_lines rl JOIN items ri ON ri.id = rl.item_id WHERE ri.warehouse_id = w.id) + (SELECT COUNT(*) FROM tool_stock ts WHERE ts.warehouse_id = w.id) + (SELECT COUNT(*) FROM tool_movements tm WHERE tm.source_warehouse_id = w.id OR tm.destination_warehouse_id = w.id) AS history_count, (SELECT COALESCE(SUM(ts.quantity), 0) FROM tool_stock ts WHERE ts.warehouse_id = w.id) AS tool_stock, (SELECT ROUND(COALESCE(SUM(CASE WHEN m.kind = 'IN' THEN m.quantity WHEN m.kind = 'OUT' THEN -m.quantity ELSE 0 END), 0), 1) FROM items i LEFT JOIN movements m ON m.item_id = i.id WHERE i.warehouse_id = w.id AND i.is_deleted = 0) AS stock FROM warehouses w ORDER BY w.name COLLATE NOCASE"
        $categories = Get-QueryRows "SELECT c.id, c.name, (SELECT COUNT(*) FROM items i WHERE i.category_id = c.id) AS item_count, (SELECT ROUND(COALESCE(SUM(CASE WHEN m.kind = 'IN' THEN m.quantity WHEN m.kind = 'OUT' THEN -m.quantity ELSE 0 END), 0), 1) FROM items i LEFT JOIN movements m ON m.item_id = i.id WHERE i.category_id = c.id AND i.is_deleted = 0) AS stock FROM categories c ORDER BY c.name COLLATE NOCASE"
        $items = Get-QueryRows (Get-StockSql)
        $sessionToken = Get-SessionToken $request
        $sessionUser = $script:SessionUsers[$sessionToken]
        Write-Json $response 200 @{ username = [string]$sessionUser.username; role = [string]$sessionUser.role; warehouses = $warehouses; categories = $categories; items = $items }
        return
    }

    if ($method -eq 'GET' -and $path -eq '/api/tools') {
        if (-not (Test-AdminSession $request)) { throw [System.ArgumentException]::new('Evidenciju alata može da pregleda samo administrator.') }
        $toolWarehouse = Get-QueryRows "SELECT id FROM warehouses WHERE name = 'Skladište alata' COLLATE NOCASE LIMIT 1"
        $defectiveWarehouse = Get-QueryRows "SELECT id FROM warehouses WHERE name = 'Neispravan alat' COLLATE NOCASE LIMIT 1"
        $toolWarehouseId = if ($toolWarehouse.Count -eq 1) { [int]$toolWarehouse[0].id } else { 0 }
        $defectiveWarehouseId = if ($defectiveWarehouse.Count -eq 1) { [int]$defectiveWarehouse[0].id } else { 0 }
        $tools = @()
        $issues = @()
        $toolMovements = @()
        if ($toolWarehouseId -gt 0) {
            $defectiveStockSql = if ($defectiveWarehouseId -gt 0) { "(SELECT COALESCE(quantity, 0) FROM tool_stock WHERE tool_id = t.id AND warehouse_id = $defectiveWarehouseId)" } else { '0' }
            $tools = Get-QueryRows "SELECT t.id, t.sku, t.name, COALESCE((SELECT quantity FROM tool_stock WHERE tool_id = t.id AND warehouse_id = $toolWarehouseId), 0) AS available_stock, COALESCE($defectiveStockSql, 0) AS defective_stock FROM tools t WHERE t.is_deleted = 0 ORDER BY t.sku COLLATE NOCASE"
            $issues = Get-QueryRows "SELECT h.id AS issue_id, h.created_at, h.created_by, h.recipient, h.location, h.job, h.work_order_number, l.tool_id, l.quantity, l.outstanding_quantity, t.sku, t.name FROM tool_issues h JOIN tool_issue_lines l ON l.issue_id = h.id JOIN tools t ON t.id = l.tool_id WHERE l.outstanding_quantity > 0 ORDER BY h.id DESC, t.sku COLLATE NOCASE LIMIT 500"
            $toolMovements = Get-QueryRows "SELECT m.id, m.kind, CASE m.kind WHEN 'ISSUE' THEN 'Zaduženje' WHEN 'RETURN' THEN 'Povrat' WHEN 'DEFECTIVE' THEN 'Neispravan alat' ELSE 'Dopuna' END AS kind_label, m.quantity, m.note, m.created_by, m.created_at, t.sku, t.name, COALESCE(source.name, '') AS source_name, COALESCE(destination.name, '') AS destination_name FROM tool_movements m JOIN tools t ON t.id = m.tool_id LEFT JOIN warehouses source ON source.id = m.source_warehouse_id LEFT JOIN warehouses destination ON destination.id = m.destination_warehouse_id ORDER BY m.id DESC LIMIT 100"
        }
        Write-Json $response 200 @{
            tools = $tools
            issues = $issues
            movements = $toolMovements
            toolWarehouseId = if ($toolWarehouseId -gt 0) { $toolWarehouseId } else { $null }
            defectiveWarehouseId = if ($defectiveWarehouseId -gt 0) { $defectiveWarehouseId } else { $null }
        }
        return
    }

    if ($method -eq 'POST' -and $path -eq '/api/tools') {
        if (-not (Test-AdminSession $request)) { throw [System.ArgumentException]::new('Pristup je dozvoljen samo administratoru.') }
        $body = Get-RequestBody $request
        $sku = ([string]$body.sku).Trim()
        $name = ([string]$body.name).Trim()
        $quantity = Get-BodyNumber $body 'quantity' 0
        if ($sku -notmatch '^[A-Za-z0-9._/-]{1,60}$') { throw [System.ArgumentException]::new('Šifra alata mora imati 1 do 60 dozvoljenih znakova.') }
        if ($name.Length -lt 2 -or $name.Length -gt 120) { throw [System.ArgumentException]::new('Naziv alata mora imati 2 do 120 znakova.') }
        if ((Get-QueryRows "SELECT id FROM tools WHERE sku = $(Get-SqlValue $sku)").Count -gt 0) { throw [System.ArgumentException]::new('Šifra alata već postoji.') }
        $toolWarehouse = Get-QueryRows "SELECT id FROM warehouses WHERE name = 'Skladište alata' COLLATE NOCASE LIMIT 1"
        if ($toolWarehouse.Count -ne 1) { throw [System.ArgumentException]::new('Prvo kreiraj magacin „Skladište alata“.') }
        $toolWarehouseId = [int]$toolWarehouse[0].id
        $sessionUser = Get-CurrentSessionUser $request
        $now = [DateTimeOffset]::UtcNow.ToString('o')
        [WarehouseSqlite]::Execute('BEGIN IMMEDIATE;')
        try {
            [WarehouseSqlite]::Execute("INSERT INTO tools (sku, name, created_at) VALUES ($(Get-SqlValue $sku), $(Get-SqlValue $name), $(Get-SqlValue $now));")
            $toolId = [WarehouseSqlite]::LastInsertId()
            [WarehouseSqlite]::Execute("INSERT INTO tool_stock (tool_id, warehouse_id, quantity) VALUES ($toolId, $toolWarehouseId, $quantity);")
            if ($quantity -gt 0) {
                [WarehouseSqlite]::Execute("INSERT INTO tool_movements (tool_id, destination_warehouse_id, kind, quantity, note, created_by, created_at) VALUES ($toolId, $toolWarehouseId, 'ADD', $quantity, 'Početno stanje', $(Get-SqlValue ([string]$sessionUser.username)), $(Get-SqlValue $now));")
            }
            [WarehouseSqlite]::Execute('COMMIT;')
        }
        catch {
            try { [WarehouseSqlite]::Execute('ROLLBACK;') }
            catch { Write-Host "Tool creation rollback failed: $($_.Exception.Message)" -ForegroundColor Red }
            throw
        }
        Write-Json $response 201 @{ id = $toolId; sku = $sku }
        return
    }

    if (($method -eq 'PUT' -or $method -eq 'DELETE') -and $path -match '^/api/tools/([0-9]+)$') {
        if (-not (Test-AdminSession $request)) { throw [System.ArgumentException]::new('Pristup je dozvoljen samo administratoru.') }
        $toolId = 0
        if (-not [int]::TryParse($Matches[1], [ref]$toolId) -or $toolId -lt 1) { throw [System.ArgumentException]::new('ID alata nije ispravan.') }
        $tool = Get-QueryRows "SELECT id, sku, name, is_deleted FROM tools WHERE id = $toolId"
        if ($tool.Count -ne 1 -or [int]$tool[0].is_deleted -eq 1) { throw [System.ArgumentException]::new('Alat nije pronađen.') }

        if ($method -eq 'DELETE') {
            $activeIssueLines = Get-QueryRows "SELECT COUNT(*) AS count FROM tool_issue_lines WHERE tool_id = $toolId AND outstanding_quantity > 0"
            if ([int]$activeIssueLines[0].count -gt 0) {
                throw [System.ArgumentException]::new('Alat se ne može obrisati dok postoji aktivno zaduženje.')
            }
            [WarehouseSqlite]::Execute('BEGIN IMMEDIATE;')
            try {
                [WarehouseSqlite]::Execute("DELETE FROM tool_stock WHERE tool_id = $toolId;")
                [WarehouseSqlite]::Execute("UPDATE tools SET is_deleted = 1 WHERE id = $toolId;")
                [WarehouseSqlite]::Execute('COMMIT;')
            }
            catch {
                try { [WarehouseSqlite]::Execute('ROLLBACK;') }
                catch { Write-Host "Tool deletion rollback failed: $($_.Exception.Message)" -ForegroundColor Red }
                throw
            }
            Write-Json $response 200 @{ ok = $true }
            return
        }

        $body = Get-RequestBody $request
        $sku = ([string]$body.sku).Trim()
        $name = ([string]$body.name).Trim()
        if ($sku -notmatch '^[A-Za-z0-9._/-]{1,60}$') { throw [System.ArgumentException]::new('Šifra alata mora imati 1 do 60 dozvoljenih znakova.') }
        if ($name.Length -lt 2 -or $name.Length -gt 120) { throw [System.ArgumentException]::new('Naziv alata mora imati 2 do 120 znakova.') }
        if ((Get-QueryRows "SELECT id FROM tools WHERE sku = $(Get-SqlValue $sku) AND id <> $toolId").Count -gt 0) {
            throw [System.ArgumentException]::new('Šifra alata već postoji.')
        }
        [WarehouseSqlite]::Execute("UPDATE tools SET sku = $(Get-SqlValue $sku), name = $(Get-SqlValue $name) WHERE id = $toolId;")
        Write-Json $response 200 @{ id = $toolId; sku = $sku; name = $name }
        return
    }

    if ($method -eq 'POST' -and $path -match '^/api/tools/([0-9]+)/stock$') {
        if (-not (Test-AdminSession $request)) { throw [System.ArgumentException]::new('Pristup je dozvoljen samo administratoru.') }
        $toolId = 0
        if (-not [int]::TryParse($Matches[1], [ref]$toolId) -or $toolId -lt 1) { throw [System.ArgumentException]::new('ID alata nije ispravan.') }
        $body = Get-RequestBody $request
        $quantity = Get-BodyNumber $body 'quantity'
        if ((Get-QueryRows "SELECT id FROM tools WHERE id = $toolId").Count -ne 1) { throw [System.ArgumentException]::new('Alat nije pronađen.') }
        $toolWarehouse = Get-QueryRows "SELECT id FROM warehouses WHERE name = 'Skladište alata' COLLATE NOCASE LIMIT 1"
        if ($toolWarehouse.Count -ne 1) { throw [System.ArgumentException]::new('Magacin „Skladište alata“ nije pronađen.') }
        $toolWarehouseId = [int]$toolWarehouse[0].id
        $sessionUser = Get-CurrentSessionUser $request
        $now = [DateTimeOffset]::UtcNow.ToString('o')
        [WarehouseSqlite]::Execute('BEGIN IMMEDIATE;')
        try {
            $balance = Get-QueryRows "SELECT quantity FROM tool_stock WHERE tool_id = $toolId AND warehouse_id = $toolWarehouseId"
            if ($balance.Count -eq 1) {
                [WarehouseSqlite]::Execute("UPDATE tool_stock SET quantity = quantity + $quantity WHERE tool_id = $toolId AND warehouse_id = $toolWarehouseId;")
            }
            else {
                [WarehouseSqlite]::Execute("INSERT INTO tool_stock (tool_id, warehouse_id, quantity) VALUES ($toolId, $toolWarehouseId, $quantity);")
            }
            [WarehouseSqlite]::Execute("INSERT INTO tool_movements (tool_id, destination_warehouse_id, kind, quantity, note, created_by, created_at) VALUES ($toolId, $toolWarehouseId, 'ADD', $quantity, 'Dopuna stanja', $(Get-SqlValue ([string]$sessionUser.username)), $(Get-SqlValue $now));")
            [WarehouseSqlite]::Execute('COMMIT;')
        }
        catch {
            try { [WarehouseSqlite]::Execute('ROLLBACK;') }
            catch { Write-Host "Tool stock rollback failed: $($_.Exception.Message)" -ForegroundColor Red }
            throw
        }
        Write-Json $response 200 @{ ok = $true }
        return
    }

    if ($method -eq 'POST' -and $path -match '^/api/tools/([0-9]+)/defective$') {
        $toolId = 0
        if (-not [int]::TryParse($Matches[1], [ref]$toolId) -or $toolId -lt 1) { throw [System.ArgumentException]::new('ID alata nije ispravan.') }
        $body = Get-RequestBody $request
        $quantity = Get-BodyNumber $body 'quantity'
        $toolWarehouse = Get-QueryRows "SELECT id FROM warehouses WHERE name = 'Skladište alata' COLLATE NOCASE LIMIT 1"
        $defectiveWarehouse = Get-QueryRows "SELECT id FROM warehouses WHERE name = 'Neispravan alat' COLLATE NOCASE LIMIT 1"
        if ($toolWarehouse.Count -ne 1) { throw [System.ArgumentException]::new('Magacin „Skladište alata“ nije pronađen.') }
        if ($defectiveWarehouse.Count -ne 1) { throw [System.ArgumentException]::new('Magacin „Neispravan alat“ nije pronađen.') }
        $toolWarehouseId = [int]$toolWarehouse[0].id
        $defectiveWarehouseId = [int]$defectiveWarehouse[0].id
        $sessionUser = Get-CurrentSessionUser $request
        $createdBy = [string]$sessionUser.username
        $now = [DateTimeOffset]::UtcNow.ToString('o')
        [WarehouseSqlite]::Execute('BEGIN IMMEDIATE;')
        try {
            $balance = Get-QueryRows "SELECT quantity FROM tool_stock WHERE tool_id = $toolId AND warehouse_id = $toolWarehouseId"
            if ($balance.Count -ne 1) { throw [System.ArgumentException]::new('Alat nije pronađen u skladištu alata.') }
            if ([int]$balance[0].quantity -lt $quantity) { throw [System.ArgumentException]::new('Nema dovoljno alata na stanju za premeštanje.') }
            [WarehouseSqlite]::Execute("UPDATE tool_stock SET quantity = quantity - $quantity WHERE tool_id = $toolId AND warehouse_id = $toolWarehouseId;")
            $defectiveBalance = Get-QueryRows "SELECT quantity FROM tool_stock WHERE tool_id = $toolId AND warehouse_id = $defectiveWarehouseId"
            if ($defectiveBalance.Count -eq 1) {
                [WarehouseSqlite]::Execute("UPDATE tool_stock SET quantity = quantity + $quantity WHERE tool_id = $toolId AND warehouse_id = $defectiveWarehouseId;")
            }
            else {
                [WarehouseSqlite]::Execute("INSERT INTO tool_stock (tool_id, warehouse_id, quantity) VALUES ($toolId, $defectiveWarehouseId, $quantity);")
            }
            [WarehouseSqlite]::Execute("INSERT INTO tool_movements (tool_id, source_warehouse_id, destination_warehouse_id, kind, quantity, note, created_by, created_at) VALUES ($toolId, $toolWarehouseId, $defectiveWarehouseId, 'DEFECTIVE', $quantity, 'Premeštanje neispravnog alata', $(Get-SqlValue $createdBy), $(Get-SqlValue $now));")
            [WarehouseSqlite]::Execute('COMMIT;')
        }
        catch {
            try { [WarehouseSqlite]::Execute('ROLLBACK;') }
            catch { Write-Host "Defective tool transfer rollback failed: $($_.Exception.Message)" -ForegroundColor Red }
            throw
        }
        Write-Json $response 200 @{ ok = $true }
        return
    }

    if ($method -eq 'POST' -and $path -eq '/api/tools/issues') {
        $body = Get-RequestBody $request
        $recipient = ([string]$body.recipient).Trim()
        $location = ([string]$body.location).Trim()
        $job = ([string]$body.job).Trim()
        $workOrderNumber = ([string]$body.workOrderNumber).Trim()
        foreach ($field in @(@{ name = 'Primalac'; value = $recipient; min = 2; max = 120 }, @{ name = 'Lokacija'; value = $location; min = 2; max = 160 }, @{ name = 'Posao'; value = $job; min = 2; max = 160 }, @{ name = 'Broj naloga'; value = $workOrderNumber; min = 1; max = 80 })) {
            if ($field.value.Length -lt $field.min -or $field.value.Length -gt $field.max) { throw [System.ArgumentException]::new("$($field.name) nije ispravan.") }
        }
        if ($null -eq $body.items) { throw [System.ArgumentException]::new('Izaberi bar jedan alat.') }
        $lines = @{}
        foreach ($line in $body.items) {
            $toolId = Get-BodyNumber $line 'toolId'
            $quantity = Get-BodyNumber $line 'quantity'
            if ($lines.ContainsKey([string]$toolId)) { throw [System.ArgumentException]::new('Svaki alat može biti izabran samo jednom.') }
            $lines[[string]$toolId] = $quantity
        }
        if ($lines.Count -eq 0 -or $lines.Count -gt 100) { throw [System.ArgumentException]::new('Zaduženje mora sadržati 1 do 100 različitih alata.') }
        $toolWarehouse = Get-QueryRows "SELECT id FROM warehouses WHERE name = $(Get-SqlValue 'Skladište alata') COLLATE NOCASE LIMIT 1"
        if ($toolWarehouse.Count -ne 1) { throw [System.ArgumentException]::new('Magacin „Skladište alata“ nije pronađen.') }
        $toolWarehouseId = [int]$toolWarehouse[0].id
        $sessionUser = Get-CurrentSessionUser $request
        $createdBy = [string]$sessionUser.username
        $now = [DateTimeOffset]::UtcNow.ToString('o')
        [WarehouseSqlite]::Execute('BEGIN IMMEDIATE;')
        try {
            foreach ($key in $lines.Keys) {
                $toolId = [int]$key
                $balance = Get-QueryRows "SELECT s.quantity FROM tools t JOIN tool_stock s ON s.tool_id = t.id WHERE t.id = $toolId AND s.warehouse_id = $toolWarehouseId"
                if ($balance.Count -ne 1) { throw [System.ArgumentException]::new("Alat #$toolId nije pronađen u skladištu alata.") }
                if ([int]$balance[0].quantity -lt [int]$lines[$key]) { throw [System.ArgumentException]::new("Nema dovoljno alata #$toolId na stanju.") }
            }
            [WarehouseSqlite]::Execute("INSERT INTO tool_issues (recipient, location, job, work_order_number, created_by, created_at) VALUES ($(Get-SqlValue $recipient), $(Get-SqlValue $location), $(Get-SqlValue $job), $(Get-SqlValue $workOrderNumber), $(Get-SqlValue $createdBy), $(Get-SqlValue $now));")
            $issueId = [WarehouseSqlite]::LastInsertId()
            foreach ($key in $lines.Keys) {
                $toolId = [int]$key
                $quantity = [int]$lines[$key]
                [WarehouseSqlite]::Execute("UPDATE tool_stock SET quantity = quantity - $quantity WHERE tool_id = $toolId AND warehouse_id = $toolWarehouseId;")
                [WarehouseSqlite]::Execute("INSERT INTO tool_issue_lines (issue_id, tool_id, quantity, outstanding_quantity) VALUES ($issueId, $toolId, $quantity, $quantity);")
                $issueNote = "Zaduženje #$issueId - $workOrderNumber"
                [WarehouseSqlite]::Execute("INSERT INTO tool_movements (tool_id, source_warehouse_id, issue_id, kind, quantity, note, created_by, created_at) VALUES ($toolId, $toolWarehouseId, $issueId, 'ISSUE', $quantity, $(Get-SqlValue $issueNote), $(Get-SqlValue $createdBy), $(Get-SqlValue $now));")
            }
            [WarehouseSqlite]::Execute('COMMIT;')
        }
        catch {
            try { [WarehouseSqlite]::Execute('ROLLBACK;') }
            catch { Write-Host "Tool issue rollback failed: $($_.Exception.Message)" -ForegroundColor Red }
            throw
        }
        Write-Json $response 201 @{ id = $issueId; workOrderNumber = $workOrderNumber; createdAt = $now }
        return
    }

    if ($method -eq 'POST' -and $path -match '^/api/tools/issues/([0-9]+)/resolve$') {
        $issueId = 0
        if (-not [int]::TryParse($Matches[1], [ref]$issueId) -or $issueId -lt 1) { throw [System.ArgumentException]::new('ID zaduženja nije ispravan.') }
        $body = Get-RequestBody $request
        $toolId = Get-BodyNumber $body 'toolId'
        $quantity = Get-BodyNumber $body 'quantity'
        $action = [string]$body.action
        if ($action -notin @('RETURN', 'DEFECTIVE')) { throw [System.ArgumentException]::new('Izaberi povrat ili premeštanje neispravnog alata.') }
        $toolWarehouse = Get-QueryRows "SELECT id FROM warehouses WHERE name = 'Skladište alata' COLLATE NOCASE LIMIT 1"
        $defectiveWarehouse = Get-QueryRows "SELECT id FROM warehouses WHERE name = 'Neispravan alat' COLLATE NOCASE LIMIT 1"
        if ($toolWarehouse.Count -ne 1) { throw [System.ArgumentException]::new('Magacin „Skladište alata“ nije pronađen.') }
        if ($action -eq 'DEFECTIVE' -and $defectiveWarehouse.Count -ne 1) { throw [System.ArgumentException]::new('Magacin „Neispravan alat“ nije pronađen.') }
        $toolWarehouseId = [int]$toolWarehouse[0].id
        $destinationWarehouseId = if ($action -eq 'RETURN') { $toolWarehouseId } else { [int]$defectiveWarehouse[0].id }
        $sessionUser = Get-CurrentSessionUser $request
        $createdBy = [string]$sessionUser.username
        $now = [DateTimeOffset]::UtcNow.ToString('o')
        [WarehouseSqlite]::Execute('BEGIN IMMEDIATE;')
        try {
            $issueLine = Get-QueryRows "SELECT outstanding_quantity FROM tool_issue_lines WHERE issue_id = $issueId AND tool_id = $toolId"
            if ($issueLine.Count -ne 1) { throw [System.ArgumentException]::new('Stavka zaduženja nije pronađena.') }
            if ([int]$issueLine[0].outstanding_quantity -lt $quantity) { throw [System.ArgumentException]::new('Količina je veća od preostalog zaduženja.') }
            [WarehouseSqlite]::Execute("UPDATE tool_issue_lines SET outstanding_quantity = outstanding_quantity - $quantity WHERE issue_id = $issueId AND tool_id = $toolId;")
            $balance = Get-QueryRows "SELECT quantity FROM tool_stock WHERE tool_id = $toolId AND warehouse_id = $destinationWarehouseId"
            if ($balance.Count -eq 1) {
                [WarehouseSqlite]::Execute("UPDATE tool_stock SET quantity = quantity + $quantity WHERE tool_id = $toolId AND warehouse_id = $destinationWarehouseId;")
            }
            else {
                [WarehouseSqlite]::Execute("INSERT INTO tool_stock (tool_id, warehouse_id, quantity) VALUES ($toolId, $destinationWarehouseId, $quantity);")
            }
            $kind = if ($action -eq 'RETURN') { 'RETURN' } else { 'DEFECTIVE' }
            $note = if ($action -eq 'RETURN') { "Povrat sa zaduženja #$issueId" } else { "Premeštanje sa zaduženja #$issueId" }
            [WarehouseSqlite]::Execute("INSERT INTO tool_movements (tool_id, destination_warehouse_id, issue_id, kind, quantity, note, created_by, created_at) VALUES ($toolId, $destinationWarehouseId, $issueId, '$kind', $quantity, $(Get-SqlValue $note), $(Get-SqlValue $createdBy), $(Get-SqlValue $now));")
            [WarehouseSqlite]::Execute('COMMIT;')
        }
        catch {
            try { [WarehouseSqlite]::Execute('ROLLBACK;') }
            catch { Write-Host "Tool resolution rollback failed: $($_.Exception.Message)" -ForegroundColor Red }
            throw
        }
        Write-Json $response 200 @{ ok = $true }
        return
    }

    if (($method -eq 'PUT' -or $method -eq 'DELETE') -and $path -match '^/api/(warehouses|categories)/([0-9]+)$') {
        if (-not (Test-AdminSession $request)) { throw [System.ArgumentException]::new('Pristup je dozvoljen samo administratoru.') }
        $entityType = [string]$Matches[1]
        $entityId = 0
        if (-not [int]::TryParse($Matches[2], [ref]$entityId) -or $entityId -lt 1) {
            throw [System.ArgumentException]::new('ID nije ispravan.')
        }
        $table = if ($entityType -eq 'warehouses') { 'warehouses' } else { 'categories' }
        $foreignKey = if ($entityType -eq 'warehouses') { 'warehouse_id' } else { 'category_id' }
        $entity = Get-QueryRows "SELECT id, name FROM $table WHERE id = $entityId"
        if ($entity.Count -ne 1) { throw [System.ArgumentException]::new('Stavka nije pronadjena.') }
        if ($method -eq 'DELETE') {
            [WarehouseSqlite]::Execute('BEGIN IMMEDIATE;')
            try {
                $stock = Get-QueryRows "SELECT ROUND(COALESCE(SUM(CASE WHEN m.kind = 'IN' THEN m.quantity WHEN m.kind = 'OUT' THEN -m.quantity ELSE 0 END), 0), 1) AS quantity FROM items i LEFT JOIN movements m ON m.item_id = i.id WHERE i.$foreignKey = $entityId AND i.is_deleted = 0"
                if ((ConvertTo-StockDecimal $stock[0].quantity) -ne 0) {
                    throw [System.ArgumentException]::new('Stavka moze da se obrise samo kada je stanje nula.')
                }
                if ($entityType -eq 'warehouses') {
                    $toolStockCount = Get-QueryRows "SELECT COUNT(*) AS count FROM tool_stock WHERE warehouse_id = $entityId"
                    $toolMovementCount = Get-QueryRows "SELECT COUNT(*) AS count FROM tool_movements WHERE source_warehouse_id = $entityId OR destination_warehouse_id = $entityId"
                    if ([int]$toolStockCount[0].count -gt 0 -or [int]$toolMovementCount[0].count -gt 0) {
                        throw [System.ArgumentException]::new('Magacin se ne može obrisati jer se koristi u evidenciji alata.')
                    }
                    $orderCount = Get-QueryRows "SELECT COUNT(*) AS count FROM orders WHERE warehouse_id = $entityId"
                    $movementCount = Get-QueryRows "SELECT COUNT(*) AS count FROM movements WHERE warehouse_id = $entityId"
                    $itemHistoryCount = Get-QueryRows "SELECT COUNT(*) AS count FROM items i WHERE i.warehouse_id = $entityId AND (EXISTS (SELECT 1 FROM movements m WHERE m.item_id = i.id) OR EXISTS (SELECT 1 FROM order_lines ol WHERE ol.item_id = i.id) OR EXISTS (SELECT 1 FROM requisition_lines rl JOIN requisitions r ON r.id = rl.requisition_id WHERE rl.item_id = i.id AND r.status <> 'HANDED_OVER' AND r.cancelled_at IS NULL AND rl.cancelled_at IS NULL))"
                    if ([int]$orderCount[0].count -gt 0 -or [int]$movementCount[0].count -gt 0 -or [int]$itemHistoryCount[0].count -gt 0) {
                        throw [System.ArgumentException]::new('Magacin se ne moze obrisati jer postoje sacuvani nalozi ili promet.')
                    }
                    [WarehouseSqlite]::Execute("DELETE FROM items WHERE warehouse_id = $entityId;")
                }
                else {
                    [WarehouseSqlite]::Execute("UPDATE items SET category_id = NULL WHERE category_id = $entityId;")
                }
                [WarehouseSqlite]::Execute("DELETE FROM $table WHERE id = $entityId;")
                [WarehouseSqlite]::Execute('COMMIT;')
            }
            catch {
                try { [WarehouseSqlite]::Execute('ROLLBACK;') }
                catch { Write-Host "Settings deletion rollback failed: $($_.Exception.Message)" -ForegroundColor Red }
                throw
            }
            Write-Json $response 200 @{ ok = $true }
            return
        }
        $body = Get-RequestBody $request
        $name = ([string]$body.name).Trim()
        if ($name.Length -lt 2 -or $name.Length -gt 80) {
            throw [System.ArgumentException]::new('Naziv mora imati 2 do 80 znakova.')
        }
        if ((Get-QueryRows "SELECT id FROM $table WHERE name = $(Get-SqlValue $name) AND id <> $entityId").Count -gt 0) {
            throw [System.ArgumentException]::new('Naziv je vec u upotrebi.')
        }
        if ($entityType -eq 'warehouses' -and [string]$entity[0].name -in @('Skladište alata', 'Neispravan alat') -and $name -ine [string]$entity[0].name) {
            throw [System.ArgumentException]::new('Naziv magacina ne može da se promeni jer je vezan za evidenciju alata.')
        }
        [WarehouseSqlite]::Execute("UPDATE $table SET name = $(Get-SqlValue $name) WHERE id = $entityId;")
        Write-Json $response 200 @{ id = $entityId; name = $name }
        return
    }

    if (($method -eq 'GET' -or $method -eq 'POST') -and $path -eq '/api/users') {
        if (-not (Test-AdminSession $request)) { throw [System.ArgumentException]::new('Pristup je dozvoljen samo administratoru.') }
        if ($method -eq 'GET') {
            $users = Get-QueryRows 'SELECT id, username, active, created_at FROM users ORDER BY username COLLATE NOCASE'
            Write-Json $response 200 @{ users = $users }
            return
        }
        $body = Get-RequestBody $request
        $username = ([string]$body.username).Trim()
        $password = [string]$body.password
        if ($username.Length -lt 3 -or $username.Length -gt 40) { throw [System.ArgumentException]::new('Korisničko ime mora imati 3 do 40 znakova.') }
        if ($password.Length -lt 10) { throw [System.ArgumentException]::new('Lozinka mora imati najmanje 10 znakova.') }
        if ((Get-QueryRows "SELECT id FROM users WHERE username = $(Get-SqlValue $username)").Count -gt 0 -or
            (Get-QueryRows "SELECT id FROM administrators WHERE username = $(Get-SqlValue $username)").Count -gt 0) {
            throw [System.ArgumentException]::new('Korisničko ime već postoji.')
        }
        $salt = [WarehouseSqlite]::NewSalt()
        $hash = [WarehouseSqlite]::HashPassword($password, $salt)
        $now = [DateTimeOffset]::UtcNow.ToString('o')
        [WarehouseSqlite]::Execute("INSERT INTO users (username, password_salt, password_hash, active, created_at) VALUES ($(Get-SqlValue $username), $(Get-SqlValue $salt), $(Get-SqlValue $hash), 1, $(Get-SqlValue $now));")
        Write-Json $response 201 @{ id = [WarehouseSqlite]::LastInsertId(); username = $username }
        return
    }

    if ($method -eq 'POST' -and $path -eq '/api/warehouses') {
        if (-not (Test-AdminSession $request)) { throw [System.ArgumentException]::new('Pristup je dozvoljen samo administratoru.') }
        $body = Get-RequestBody $request
        $name = ([string]$body.name).Trim()
        if ($name.Length -lt 2 -or $name.Length -gt 80) { throw [System.ArgumentException]::new('Warehouse name must be 2 to 80 characters long.') }
        $now = [DateTimeOffset]::UtcNow.ToString('o')
        [WarehouseSqlite]::Execute("INSERT INTO warehouses (name, created_at) VALUES ($(Get-SqlValue $name), $(Get-SqlValue $now));")
        Write-Json $response 201 @{ id = [WarehouseSqlite]::LastInsertId(); name = $name }
        return
    }

    if ($method -eq 'POST' -and $path -eq '/api/categories') {
        if (-not (Test-AdminSession $request)) { throw [System.ArgumentException]::new('Pristup je dozvoljen samo administratoru.') }
        $body = Get-RequestBody $request
        $name = ([string]$body.name).Trim()
        if ($name.Length -lt 2 -or $name.Length -gt 80) { throw [System.ArgumentException]::new('Category name must be 2 to 80 characters long.') }
        [WarehouseSqlite]::Execute("INSERT INTO categories (name) VALUES ($(Get-SqlValue $name));")
        Write-Json $response 201 @{ id = [WarehouseSqlite]::LastInsertId(); name = $name }
        return
    }

    if ($method -eq 'POST' -and $path -eq '/api/items') {
        if (-not (Test-AdminSession $request)) { throw [System.ArgumentException]::new('Pristup je dozvoljen samo administratoru.') }
        $body = Get-RequestBody $request
        $warehouseId = Get-BodyNumber $body 'warehouseId'
        $sku = ([string]$body.sku).Trim()
        $description = ([string]$body.description).Trim()
        $unit = if ([string]$body.unit) { [string]$body.unit } else { 'kom' }
        $minimumStock = if ($null -ne $body.minimumStock) { Get-BodyQuantity $body 'minimumStock' 0 $unit } else { [decimal]0 }
        if ($sku -notmatch '^[A-Za-z0-9._/-]{1,60}$') { throw [System.ArgumentException]::new('Code must contain 1 to 60 letters, digits, dots, dashes or slashes.') }
        if ($description.Length -lt 2 -or $description.Length -gt 240) { throw [System.ArgumentException]::new('Description must be 2 to 240 characters long.') }
        if ($unit -cnotin @('kom', 'm', 'kg', 'g', 'l')) { throw [System.ArgumentException]::new('Merna jedinica nije ispravna.') }
        if ((Get-QueryRows "SELECT id FROM warehouses WHERE id = $warehouseId").Count -ne 1) { throw [System.ArgumentException]::new('Warehouse not found.') }
        $categoryId = 'NULL'
        if ([string]$body.categoryId) {
            $categoryNumber = 0
            if (-not [int]::TryParse([string]$body.categoryId, [ref]$categoryNumber) -or $categoryNumber -lt 1) { throw [System.ArgumentException]::new('Category is invalid.') }
            if ((Get-QueryRows "SELECT id FROM categories WHERE id = $categoryNumber").Count -ne 1) { throw [System.ArgumentException]::new('Category not found.') }
            $categoryId = [string]$categoryNumber
        }
        $row = ([string]$body.row).Trim()
        $shelf = ([string]$body.shelf).Trim()
        $level = ([string]$body.level).Trim()
        $now = [DateTimeOffset]::UtcNow.ToString('o')
        $sql = "INSERT INTO items (warehouse_id, category_id, sku, description, unit, minimum_stock, row_code, shelf_code, level_code, created_at) VALUES ($warehouseId, $categoryId, $(Get-SqlValue $sku), $(Get-SqlValue $description), $(Get-SqlValue $unit), $(Get-SqlNumber $minimumStock), $(Get-SqlValue $row), $(Get-SqlValue $shelf), $(Get-SqlValue $level), $(Get-SqlValue $now));"
        [WarehouseSqlite]::Execute($sql)
        Write-Json $response 201 @{ id = [WarehouseSqlite]::LastInsertId(); sku = $sku }
        return
    }

    if ($method -eq 'POST' -and $path -eq '/api/items/import') {
        if (-not (Test-AdminSession $request)) { throw [System.ArgumentException]::new('Pristup je dozvoljen samo administratoru.') }
        $body = Get-RequestBody $request
        $rows = @($body.rows)
        if ($rows.Count -lt 1 -or $rows.Count -gt 500) {
            throw [System.ArgumentException]::new('Import must contain 1 to 500 rows.')
        }
        $issues = New-Object System.Collections.Generic.List[object]
        $importedCount = 0
        $duplicateCount = 0
        $rejectedCount = 0
        [WarehouseSqlite]::Execute('BEGIN IMMEDIATE;')
        try {
            foreach ($record in $rows) {
                $rowNumber = 0
                if (-not [int]::TryParse([string]$record.rowNumber, [ref]$rowNumber) -or $rowNumber -lt 1) {
                    $rowNumber = $importedCount + $duplicateCount + $rejectedCount + 2
                }
                $sku = ([string]$record.sku).Trim()
                $warehouseName = ([string]$record.warehouse).Trim()
                $categoryName = ([string]$record.category).Trim()
                $description = ([string]$record.description).Trim()
                $reason = $null
                if ($sku -notmatch '^[A-Za-z0-9._/-]{1,60}$') { $reason = 'invalid_sku' }
                elseif ($warehouseName.Length -lt 2 -or $warehouseName.Length -gt 80) { $reason = 'invalid_warehouse' }
                elseif ($categoryName.Length -eq 1 -or $categoryName.Length -gt 80) { $reason = 'invalid_category' }
                elseif ($description.Length -lt 2 -or $description.Length -gt 240) { $reason = 'invalid_description' }
                if ($reason) {
                    $rejectedCount++
                    $issues.Add(@{ rowNumber = $rowNumber; sku = $sku; reason = $reason })
                    continue
                }
                if ((Get-QueryRows "SELECT id FROM items WHERE sku = $(Get-SqlValue $sku)").Count -gt 0) {
                    $duplicateCount++
                    $issues.Add(@{ rowNumber = $rowNumber; sku = $sku; reason = 'duplicate_sku' })
                    continue
                }

                $now = [DateTimeOffset]::UtcNow.ToString('o')
                [WarehouseSqlite]::Execute("INSERT OR IGNORE INTO warehouses (name, created_at) VALUES ($(Get-SqlValue $warehouseName), $(Get-SqlValue $now));")
                $warehouse = Get-QueryRows "SELECT id FROM warehouses WHERE name = $(Get-SqlValue $warehouseName)"
                if ($warehouse.Count -ne 1) { throw [System.InvalidOperationException]::new('Unable to resolve imported warehouse.') }
                $categoryId = 'NULL'
                if ($categoryName.Length -gt 0) {
                    [WarehouseSqlite]::Execute("INSERT OR IGNORE INTO categories (name) VALUES ($(Get-SqlValue $categoryName));")
                    $category = Get-QueryRows "SELECT id FROM categories WHERE name = $(Get-SqlValue $categoryName)"
                    if ($category.Count -ne 1) { throw [System.InvalidOperationException]::new('Unable to resolve imported category.') }
                    $categoryId = [string]$category[0].id
                }
                [WarehouseSqlite]::Execute("INSERT INTO items (warehouse_id, category_id, sku, description, row_code, shelf_code, level_code, created_at) VALUES ($($warehouse[0].id), $categoryId, $(Get-SqlValue $sku), $(Get-SqlValue $description), '', '', '', $(Get-SqlValue $now));")
                $importedCount++
            }
            [WarehouseSqlite]::Execute('COMMIT;')
        }
        catch {
            try { [WarehouseSqlite]::Execute('ROLLBACK;') }
            catch { Write-Host "CSV import rollback failed: $($_.Exception.Message)" -ForegroundColor Red }
            throw
        }
        Write-Json $response 200 @{
            importedCount = $importedCount
            duplicateCount = $duplicateCount
            rejectedCount = $rejectedCount
            issues = $issues.ToArray()
        }
        return
    }

    if ($method -eq 'PUT' -and $path -match '^/api/items/([0-9]+)$') {
        if (-not (Test-AdminSession $request)) { throw [System.ArgumentException]::new('Pristup je dozvoljen samo administratoru.') }
        $itemId = 0
        if (-not [int]::TryParse($Matches[1], [ref]$itemId) -or $itemId -lt 1) {
            throw [System.ArgumentException]::new('Sifra artikla nije ispravna.')
        }
        if ((Get-QueryRows "SELECT id FROM items WHERE id = $itemId AND is_deleted = 0").Count -ne 1) {
            throw [System.ArgumentException]::new('Artikal nije pronadjen.')
        }
        $body = Get-RequestBody $request
        $unit = if ([string]$body.unit) { [string]$body.unit } else { 'kom' }
        $minimumStock = if ($null -ne $body.minimumStock) {
            Get-BodyQuantity $body 'minimumStock' 0 $unit
        } else {
            $currentItem = Get-QueryRows "SELECT minimum_stock FROM items WHERE id = $itemId"
            ConvertTo-StockDecimal $currentItem[0].minimum_stock
        }
        $warehouseId = Get-BodyNumber $body 'warehouseId'
        $sku = ([string]$body.sku).Trim()
        $description = ([string]$body.description).Trim()
        if ($sku -notmatch '^[A-Za-z0-9._/-]{1,60}$') { throw [System.ArgumentException]::new('Sifra mora imati 1 do 60 slova, brojeva, tacaka, crtica ili kosih crta.') }
        if ($description.Length -lt 2 -or $description.Length -gt 240) { throw [System.ArgumentException]::new('Opis mora imati 2 do 240 znakova.') }
        if ($unit -cnotin @('kom', 'm', 'kg', 'g', 'l')) { throw [System.ArgumentException]::new('Merna jedinica nije ispravna.') }
        if ((Get-QueryRows "SELECT id FROM warehouses WHERE id = $warehouseId").Count -ne 1) { throw [System.ArgumentException]::new('Magacin nije pronadjen.') }
        if ((Get-QueryRows "SELECT id FROM items WHERE sku = $(Get-SqlValue $sku) AND id <> $itemId").Count -gt 0) {
            throw [System.ArgumentException]::new('Sifra artikla je vec u upotrebi.')
        }
        $categoryId = 'NULL'
        if ([string]$body.categoryId) {
            $categoryNumber = 0
            if (-not [int]::TryParse([string]$body.categoryId, [ref]$categoryNumber) -or $categoryNumber -lt 1) { throw [System.ArgumentException]::new('Vrsta artikla nije ispravna.') }
            if ((Get-QueryRows "SELECT id FROM categories WHERE id = $categoryNumber").Count -ne 1) { throw [System.ArgumentException]::new('Vrsta artikla nije pronadjena.') }
            $categoryId = [string]$categoryNumber
        }
        $row = ([string]$body.row).Trim()
        $shelf = ([string]$body.shelf).Trim()
        $level = ([string]$body.level).Trim()
        [WarehouseSqlite]::Execute("UPDATE items SET warehouse_id = $warehouseId, category_id = $categoryId, sku = $(Get-SqlValue $sku), description = $(Get-SqlValue $description), unit = $(Get-SqlValue $unit), minimum_stock = $(Get-SqlNumber $minimumStock), row_code = $(Get-SqlValue $row), shelf_code = $(Get-SqlValue $shelf), level_code = $(Get-SqlValue $level) WHERE id = $itemId;")
        Write-Json $response 200 @{ id = $itemId; sku = $sku }
        return
    }

    if ($method -eq 'DELETE' -and $path -match '^/api/items/([0-9]+)$') {
        if (-not (Test-AdminSession $request)) { throw [System.ArgumentException]::new('Pristup je dozvoljen samo administratoru.') }
        $itemId = 0
        if (-not [int]::TryParse($Matches[1], [ref]$itemId) -or $itemId -lt 1) {
            throw [System.ArgumentException]::new('Sifra artikla nije ispravna.')
        }
        [WarehouseSqlite]::Execute('BEGIN IMMEDIATE;')
        try {
            $item = Get-QueryRows (Get-StockSql "WHERE i.id = $itemId")
            if ($item.Count -ne 1) { throw [System.ArgumentException]::new('Artikal nije pronadjen.') }
            if ((ConvertTo-StockDecimal $item[0].stock) -gt 0) {
                throw [System.ArgumentException]::new('Artikal ne moze biti obrisan dok ima zaliha.')
            }
            $openRequisitionCount = Get-QueryRows "SELECT COUNT(*) AS count FROM requisition_lines rl JOIN requisitions r ON r.id = rl.requisition_id WHERE rl.item_id = $itemId AND r.status <> 'HANDED_OVER' AND r.cancelled_at IS NULL AND rl.cancelled_at IS NULL"
            if ([int]$openRequisitionCount[0].count -gt 0) {
                throw [System.ArgumentException]::new('Artikal ne može biti obrisan dok postoji nezavršeno trebovanje.')
            }
            $movementCount = Get-QueryRows "SELECT COUNT(*) AS count FROM movements WHERE item_id = $itemId"
            $orderLineCount = Get-QueryRows "SELECT COUNT(*) AS count FROM order_lines WHERE item_id = $itemId"
            $requisitionLineCount = Get-QueryRows "SELECT COUNT(*) AS count FROM requisition_lines WHERE item_id = $itemId"
            $archived = [int]$movementCount[0].count -gt 0 -or [int]$orderLineCount[0].count -gt 0 -or [int]$requisitionLineCount[0].count -gt 0
            if ($archived) {
                [WarehouseSqlite]::Execute("UPDATE items SET is_deleted = 1 WHERE id = $itemId AND is_deleted = 0;")
            }
            else {
                [WarehouseSqlite]::Execute("DELETE FROM items WHERE id = $itemId AND is_deleted = 0;")
            }
            [WarehouseSqlite]::Execute('COMMIT;')
        }
        catch {
            try { [WarehouseSqlite]::Execute('ROLLBACK;') }
            catch { Write-Host "Item deletion rollback failed: $($_.Exception.Message)" -ForegroundColor Red }
            throw
        }
        Write-Json $response 200 @{ ok = $true; archived = $archived }
        return
    }

    if ($method -eq 'POST' -and $path -eq '/api/receipts') {
        if (-not (Test-AdminSession $request)) { throw [System.ArgumentException]::new('Pristup je dozvoljen samo administratoru.') }
        $body = Get-RequestBody $request
        $itemId = Get-BodyNumber $body 'itemId'
        $allWarehouses = [string]$body.warehouseId -eq '__all__'
        if ($allWarehouses) {
            $items = Get-QueryRows "SELECT id, warehouse_id, unit FROM items WHERE id = $itemId AND is_deleted = 0"
            if ($items.Count -ne 1) { throw [System.ArgumentException]::new('Item not found in any warehouse.') }
        }
        else {
            $warehouseId = Get-BodyNumber $body 'warehouseId'
            $items = Get-QueryRows "SELECT id, warehouse_id, unit FROM items WHERE id = $itemId AND warehouse_id = $warehouseId AND is_deleted = 0"
            if ($items.Count -ne 1) { throw [System.ArgumentException]::new('Item not found in the selected warehouse.') }
        }
        $unit = [string]$items[0].unit
        $minimumQuantity = if ($unit -eq 'kom') { [decimal]1 } else { [decimal]0.1 }
        $quantity = Get-BodyQuantity $body 'quantity' $minimumQuantity $unit
        $sourceWarehouseId = [int]$items[0].warehouse_id
        $now = [DateTimeOffset]::UtcNow.ToString('o')
        $note = ([string]$body.note).Trim()
        [WarehouseSqlite]::Execute("INSERT INTO movements (warehouse_id, item_id, kind, quantity, note, created_at) VALUES ($sourceWarehouseId, $itemId, 'IN', $(Get-SqlNumber $quantity), $(Get-SqlValue $note), $(Get-SqlValue $now));")
        Write-Json $response 201 @{ ok = $true }
        return
    }

    if ($method -eq 'GET' -and $path -eq '/api/requisitions') {
        $sessionUser = Get-CurrentSessionUser $request
        $requestFilter = if ([string]$sessionUser.role -eq 'admin') { '1 = 1' } else { "r.created_by = $(Get-SqlValue ([string]$sessionUser.username))" }
        $rows = Get-QueryRows "SELECT r.id, r.work_order_number, r.created_by, r.status, r.created_at, r.ready_at, r.ready_by, r.handed_over_at, r.handed_over_by, r.cancelled_at, r.cancelled_by FROM requisitions r WHERE $requestFilter ORDER BY r.id DESC LIMIT 200"
        $requests = New-Object System.Collections.Generic.List[object]
        foreach ($row in $rows) {
            $requestId = [int]$row.id
            $lines = Get-QueryRows "SELECT rl.item_id, i.sku, i.description, i.unit, rl.quantity, rl.cancelled_at, rl.cancelled_by, w.name AS warehouse_name, i.row_code, i.shelf_code, i.level_code FROM requisition_lines rl JOIN items i ON i.id = rl.item_id JOIN warehouses w ON w.id = i.warehouse_id WHERE rl.requisition_id = $requestId ORDER BY i.sku COLLATE NOCASE"
            $requests.Add(@{
                id = $requestId
                work_order_number = [string]$row.work_order_number
                created_by = [string]$row.created_by
                status = [string]$row.status
                created_at = [string]$row.created_at
                ready_at = [string]$row.ready_at
                ready_by = [string]$row.ready_by
                handed_over_at = [string]$row.handed_over_at
                handed_over_by = [string]$row.handed_over_by
                cancelled_at = [string]$row.cancelled_at
                cancelled_by = [string]$row.cancelled_by
                lines = @($lines)
            })
        }
        Write-Json $response 200 @{ requisitions = $requests.ToArray() }
        return
    }

    if ($method -eq 'POST' -and $path -eq '/api/requisitions') {
        $sessionUser = Get-CurrentSessionUser $request
        if ([string]$sessionUser.role -ne 'user') { throw [System.ArgumentException]::new('Trebovanje može da kreira samo korisnik magacina.') }
        $body = Get-RequestBody $request
        $workOrderNumber = ([string]$body.workOrderNumber).Trim()
        if ($workOrderNumber.Length -lt 1 -or $workOrderNumber.Length -gt 80) { throw [System.ArgumentException]::new('Broj radnog naloga je obavezan i ne može biti duži od 80 znakova.') }
        if ($null -eq $body.items) { throw [System.ArgumentException]::new('Trebovanje mora sadržati najmanje jedan artikal.') }
        $lines = @{}
        foreach ($line in $body.items) {
            $itemId = Get-BodyNumber $line 'itemId'
            $item = Get-QueryRows "SELECT unit FROM items WHERE id = $itemId AND is_deleted = 0"
            if ($item.Count -ne 1) { throw [System.ArgumentException]::new("Artikal #$itemId nije pronađen u evidenciji.") }
            $unit = [string]$item[0].unit
            $minimumQuantity = if ($unit -eq 'kom') { [decimal]1 } else { [decimal]0.1 }
            $quantity = Get-BodyQuantity $line 'quantity' $minimumQuantity $unit
            if ($lines.ContainsKey([string]$itemId)) { throw [System.ArgumentException]::new('Svaki artikal može biti naveden samo jednom u trebovanju.') }
            $lines[[string]$itemId] = $quantity
        }
        if ($lines.Count -eq 0 -or $lines.Count -gt 200) { throw [System.ArgumentException]::new('Trebovanje mora sadržati od 1 do 200 različitih artikala.') }
        $now = [DateTimeOffset]::UtcNow.ToString('o')
        $createdBy = Get-SqlValue ([string]$sessionUser.username)
        [WarehouseSqlite]::Execute('BEGIN IMMEDIATE;')
        try {
            foreach ($key in $lines.Keys) {
                $itemId = [int]$key
                $item = Get-QueryRows (Get-StockSql "WHERE i.id = $itemId")
                if ($item.Count -ne 1) { throw [System.ArgumentException]::new("Artikal #$itemId nije pronađen u evidenciji.") }
            }
            [WarehouseSqlite]::Execute("INSERT INTO requisitions (work_order_number, created_by, status, created_at) VALUES ($(Get-SqlValue $workOrderNumber), $createdBy, 'PENDING', $(Get-SqlValue $now));")
            $requisitionId = [WarehouseSqlite]::LastInsertId()
            foreach ($key in $lines.Keys) {
                $itemId = [int]$key
                $quantity = ConvertTo-StockDecimal $lines[$key]
                [WarehouseSqlite]::Execute("INSERT INTO requisition_lines (requisition_id, item_id, quantity) VALUES ($requisitionId, $itemId, $(Get-SqlNumber $quantity));")
            }
            [WarehouseSqlite]::Execute('COMMIT;')
        }
        catch {
            try { [WarehouseSqlite]::Execute('ROLLBACK;') }
            catch { Write-Host "Requisition creation rollback failed: $($_.Exception.Message)" -ForegroundColor Red }
            throw
        }
        Write-Json $response 201 @{ id = $requisitionId; workOrderNumber = $workOrderNumber; createdAt = $now }
        return
    }

    if ($method -eq 'POST' -and $path -match '^/api/requisitions/([0-9]+)/lines/([0-9]+)/cancel$') {
        if (-not (Test-AdminSession $request)) { throw [System.ArgumentException]::new('Samo administrator može da otkazuje stavke trebovanja.') }
        $requisitionId = 0
        $itemId = 0
        if (-not [int]::TryParse($Matches[1], [ref]$requisitionId) -or $requisitionId -lt 1 -or
            -not [int]::TryParse($Matches[2], [ref]$itemId) -or $itemId -lt 1) {
            throw [System.ArgumentException]::new('ID trebovanja ili artikla nije ispravan.')
        }
        $sessionUser = Get-CurrentSessionUser $request
        $now = [DateTimeOffset]::UtcNow.ToString('o')
        $cancelledBy = Get-SqlValue ([string]$sessionUser.username)
        [WarehouseSqlite]::Execute('BEGIN IMMEDIATE;')
        try {
            $requestRow = Get-QueryRows "SELECT id, status, cancelled_at FROM requisitions WHERE id = $requisitionId"
            if ($requestRow.Count -ne 1) { throw [System.ArgumentException]::new('Trebovanje nije pronađeno.') }
            if ($null -ne $requestRow[0].cancelled_at) { throw [System.ArgumentException]::new('Trebovanje je već otkazano.') }
            if ([string]$requestRow[0].status -eq 'HANDED_OVER') { throw [System.ArgumentException]::new('Stavka ne može biti otkazana nakon predaje trebovanja.') }
            $line = Get-QueryRows "SELECT cancelled_at FROM requisition_lines WHERE requisition_id = $requisitionId AND item_id = $itemId"
            if ($line.Count -ne 1) { throw [System.ArgumentException]::new('Artikal nije pronađen u ovom trebovanju.') }
            if ($null -ne $line[0].cancelled_at) { throw [System.ArgumentException]::new('Artikal je već otkazan u ovom trebovanju.') }
            [WarehouseSqlite]::Execute("UPDATE requisition_lines SET cancelled_at = $(Get-SqlValue $now), cancelled_by = $cancelledBy WHERE requisition_id = $requisitionId AND item_id = $itemId AND cancelled_at IS NULL;")
            $activeLines = Get-QueryRows "SELECT COUNT(*) AS count FROM requisition_lines WHERE requisition_id = $requisitionId AND cancelled_at IS NULL"
            $requestCancelled = [int]$activeLines[0].count -eq 0
            if ($requestCancelled) {
                [WarehouseSqlite]::Execute("UPDATE requisitions SET cancelled_at = $(Get-SqlValue $now), cancelled_by = $cancelledBy WHERE id = $requisitionId AND cancelled_at IS NULL;")
            }
            [WarehouseSqlite]::Execute('COMMIT;')
        }
        catch {
            try { [WarehouseSqlite]::Execute('ROLLBACK;') }
            catch { Write-Host "Requisition line cancellation rollback failed: $($_.Exception.Message)" -ForegroundColor Red }
            throw
        }
        $resultStatus = if ($requestCancelled) { 'CANCELLED' } else { [string]$requestRow[0].status }
        Write-Json $response 200 @{ ok = $true; id = $requisitionId; itemId = $itemId; requestStatus = $resultStatus }
        return
    }

    if ($method -eq 'POST' -and $path -match '^/api/requisitions/([0-9]+)/cancel$') {
        if (-not (Test-AdminSession $request)) { throw [System.ArgumentException]::new('Samo administrator može da otkaže trebovanje.') }
        $requisitionId = 0
        if (-not [int]::TryParse($Matches[1], [ref]$requisitionId) -or $requisitionId -lt 1) {
            throw [System.ArgumentException]::new('ID trebovanja nije ispravan.')
        }
        $sessionUser = Get-CurrentSessionUser $request
        $now = [DateTimeOffset]::UtcNow.ToString('o')
        [WarehouseSqlite]::Execute('BEGIN IMMEDIATE;')
        try {
            $requestRow = Get-QueryRows "SELECT id, status, cancelled_at FROM requisitions WHERE id = $requisitionId"
            if ($requestRow.Count -ne 1) { throw [System.ArgumentException]::new('Trebovanje nije pronađeno.') }
            if ($null -ne $requestRow[0].cancelled_at) { throw [System.ArgumentException]::new('Trebovanje je već otkazano.') }
            if ([string]$requestRow[0].status -eq 'HANDED_OVER') { throw [System.ArgumentException]::new('Trebovanje ne može biti otkazano nakon predaje.') }
            $cancelledBy = Get-SqlValue ([string]$sessionUser.username)
            [WarehouseSqlite]::Execute("UPDATE requisitions SET cancelled_at = $(Get-SqlValue $now), cancelled_by = $cancelledBy WHERE id = $requisitionId AND cancelled_at IS NULL;")
            [WarehouseSqlite]::Execute('COMMIT;')
        }
        catch {
            try { [WarehouseSqlite]::Execute('ROLLBACK;') }
            catch { Write-Host "Requisition cancellation rollback failed: $($_.Exception.Message)" -ForegroundColor Red }
            throw
        }
        Write-Json $response 200 @{ ok = $true; id = $requisitionId; status = 'CANCELLED' }
        return
    }

    if ($method -eq 'POST' -and $path -match '^/api/requisitions/([0-9]+)/(ready|handover)$') {
        if (-not (Test-AdminSession $request)) { throw [System.ArgumentException]::new('Samo administrator može da pripremi i preda trebovanje.') }
        $requisitionId = 0
        if (-not [int]::TryParse($Matches[1], [ref]$requisitionId) -or $requisitionId -lt 1) {
            throw [System.ArgumentException]::new('ID trebovanja nije ispravan.')
        }
        $action = [string]$Matches[2]
        $sessionUser = Get-CurrentSessionUser $request
        $now = [DateTimeOffset]::UtcNow.ToString('o')
        [WarehouseSqlite]::Execute('BEGIN IMMEDIATE;')
        try {
            $requestRow = Get-QueryRows "SELECT id, work_order_number, status, created_by, cancelled_at FROM requisitions WHERE id = $requisitionId"
            if ($requestRow.Count -ne 1) { throw [System.ArgumentException]::new('Trebovanje nije pronađeno.') }
            if ($null -ne $requestRow[0].cancelled_at) { throw [System.ArgumentException]::new('Otkazano trebovanje ne može biti pripremljeno niti predato.') }
            $requiredStatus = if ($action -eq 'ready') { 'PENDING' } else { 'READY' }
            if ([string]$requestRow[0].status -ne $requiredStatus) {
                throw [System.ArgumentException]::new($(if ($action -eq 'ready') { 'Trebovanje nije na čekanju pripreme.' } else { 'Trebovanje mora biti označeno kao spremno pre potvrde predaje.' }))
            }
            $lines = Get-QueryRows "SELECT rl.item_id, rl.quantity, i.sku FROM requisition_lines rl JOIN items i ON i.id = rl.item_id WHERE rl.requisition_id = $requisitionId AND rl.cancelled_at IS NULL"
            if ($lines.Count -eq 0) { throw [System.ArgumentException]::new('Trebovanje nema aktivnih artikala.') }
            foreach ($line in $lines) {
                $itemId = [int]$line.item_id
                $item = Get-QueryRows (Get-StockSql "WHERE i.id = $itemId")
                if ($item.Count -ne 1) { throw [System.ArgumentException]::new("Artikal $($line.sku) više nije aktivan u evidenciji.") }
                $reserved = Get-QueryRows "SELECT ROUND(COALESCE(SUM(rl.quantity), 0), 1) AS quantity FROM requisition_lines rl JOIN requisitions r ON r.id = rl.requisition_id WHERE rl.item_id = $itemId AND r.status = 'READY' AND r.cancelled_at IS NULL AND rl.cancelled_at IS NULL AND r.id <> $requisitionId"
                $available = (ConvertTo-StockDecimal $item[0].stock) - (ConvertTo-StockDecimal $reserved[0].quantity)
                $requiredQuantity = ConvertTo-StockDecimal $line.quantity
                if ($available -lt $requiredQuantity) {
                    throw [System.ArgumentException]::new("Nema dovoljno neraspoređenih zaliha za $($line.sku). Dostupno: $available, potrebno: $($line.quantity).")
                }
            }
            if ($action -eq 'ready') {
                $readyBy = Get-SqlValue ([string]$sessionUser.username)
                [WarehouseSqlite]::Execute("UPDATE requisitions SET status = 'READY', ready_at = $(Get-SqlValue $now), ready_by = $readyBy WHERE id = $requisitionId AND status = 'PENDING';")
            }
            else {
                $createdBy = [string]$requestRow[0].created_by
                $workOrderNumber = [string]$requestRow[0].work_order_number
                $note = "Trebovanje #$requisitionId, RN $workOrderNumber, predato korisniku $createdBy"
                foreach ($line in $lines) {
                    $itemId = [int]$line.item_id
                    $quantity = ConvertTo-StockDecimal $line.quantity
                    $item = Get-QueryRows (Get-StockSql "WHERE i.id = $itemId")
                    $sourceWarehouseId = [int]$item[0].warehouse_id
                    [WarehouseSqlite]::Execute("INSERT INTO movements (warehouse_id, item_id, kind, quantity, note, created_at) VALUES ($sourceWarehouseId, $itemId, 'OUT', $(Get-SqlNumber $quantity), $(Get-SqlValue $note), $(Get-SqlValue $now));")
                }
                $handedOverBy = Get-SqlValue ([string]$sessionUser.username)
                [WarehouseSqlite]::Execute("UPDATE requisitions SET status = 'HANDED_OVER', handed_over_at = $(Get-SqlValue $now), handed_over_by = $handedOverBy WHERE id = $requisitionId AND status = 'READY';")
            }
            [WarehouseSqlite]::Execute('COMMIT;')
        }
        catch {
            try { [WarehouseSqlite]::Execute('ROLLBACK;') }
            catch { Write-Host "Requisition status rollback failed: $($_.Exception.Message)" -ForegroundColor Red }
            throw
        }
        $newStatus = if ($action -eq 'ready') { 'READY' } else { 'HANDED_OVER' }
        Write-Json $response 200 @{ ok = $true; id = $requisitionId; status = $newStatus }
        return
    }

    if ($method -eq 'POST' -and $path -eq '/api/orders') {
        if (-not (Test-AdminSession $request)) { throw [System.ArgumentException]::new('Direktno izdavanje je dostupno samo administratoru; korisnici šalju trebovanje.') }
        $body = Get-RequestBody $request
        $warehouseId = Get-BodyNumber $body 'warehouseId'
        $workOrderNumber = ([string]$body.workOrderNumber).Trim()
        if ($workOrderNumber.Length -lt 1 -or $workOrderNumber.Length -gt 80) { throw [System.ArgumentException]::new('Broj radnog naloga je obavezan i ne može biti duži od 80 znakova.') }
        $lines = @{}
        $orderItems = @{}
        if ($null -eq $body.items) { throw [System.ArgumentException]::new('An order must include at least one item.') }
        foreach ($line in $body.items) {
            $itemId = Get-BodyNumber $line 'itemId'
            $item = Get-QueryRows "SELECT unit FROM items WHERE id = $itemId AND is_deleted = 0"
            if ($item.Count -ne 1) { throw [System.ArgumentException]::new("Item #$itemId not found in any warehouse.") }
            $unit = [string]$item[0].unit
            $minimumQuantity = if ($unit -eq 'kom') { [decimal]1 } else { [decimal]0.1 }
            $quantity = Get-BodyQuantity $line 'quantity' $minimumQuantity $unit
            if ($lines.ContainsKey([string]$itemId)) { throw [System.ArgumentException]::new('Each item may only appear once in an order.') }
            $lines[[string]$itemId] = $quantity
        }
        if ($lines.Count -eq 0 -or $lines.Count -gt 200) { throw [System.ArgumentException]::new('An order must include 1 to 200 distinct items.') }
        $now = [DateTimeOffset]::UtcNow.ToString('o')
        [WarehouseSqlite]::Execute('BEGIN IMMEDIATE;')
        try {
            foreach ($key in $lines.Keys) {
                $itemId = [int]$key
                $item = Get-QueryRows (Get-StockSql "WHERE i.id = $itemId")
                if ($item.Count -ne 1) { throw [System.ArgumentException]::new("Item #$itemId not found in any warehouse.") }
                if ((ConvertTo-StockDecimal $item[0].stock) -lt (ConvertTo-StockDecimal $lines[$key])) { throw [System.ArgumentException]::new("Insufficient stock for $($item[0].sku). Available: $($item[0].stock).") }
                $orderItems[$key] = $item[0]
            }
            $sessionUser = Get-CurrentSessionUser $request
            $createdBy = Get-SqlValue ([string]$sessionUser.username)
            $isRead = if ([string]$sessionUser.role -eq 'admin') { '1' } else { '0' }
            [WarehouseSqlite]::Execute("INSERT INTO orders (warehouse_id, work_order_number, created_by, is_read, created_at) VALUES ($warehouseId, $(Get-SqlValue $workOrderNumber), $createdBy, $isRead, $(Get-SqlValue $now));")
            $orderId = [WarehouseSqlite]::LastInsertId()
            foreach ($key in $lines.Keys) {
                $itemId = [int]$key
                $quantity = ConvertTo-StockDecimal $lines[$key]
                $sourceWarehouseId = [int]$orderItems[$key].warehouse_id
                [WarehouseSqlite]::Execute("INSERT INTO order_lines (order_id, item_id, quantity) VALUES ($orderId, $itemId, $(Get-SqlNumber $quantity));")
                $orderNote = "Order #$orderId"
                [WarehouseSqlite]::Execute("INSERT INTO movements (warehouse_id, item_id, kind, quantity, note, order_id, created_at) VALUES ($sourceWarehouseId, $itemId, 'OUT', $(Get-SqlNumber $quantity), $(Get-SqlValue $orderNote), $orderId, $(Get-SqlValue $now));")
            }
            [WarehouseSqlite]::Execute('COMMIT;')
        }
        catch {
            try { [WarehouseSqlite]::Execute('ROLLBACK;') }
            catch { Write-Host "Order rollback failed: $($_.Exception.Message)" -ForegroundColor Red }
            throw
        }
        Write-Json $response 201 @{ id = $orderId; workOrderNumber = $workOrderNumber; createdAt = $now }
        return
    }

    if ($method -eq 'POST' -and $path -eq '/api/purchase-orders') {
        if (-not (Test-AdminSession $request)) { throw [System.ArgumentException]::new('Kreiranje naloga za porudžbinu dostupno je samo administratoru.') }
        $body = Get-RequestBody $request
        if ($null -eq $body.items) { throw [System.ArgumentException]::new('Nalog mora da sadrži najmanje jedan artikal.') }
        $lines = @{}
        $purchaseOrderItems = @{}
        foreach ($line in $body.items) {
            $itemId = Get-BodyNumber $line 'itemId'
            $item = Get-QueryRows (Get-StockSql "WHERE i.id = $itemId" -IncludeWarehouse)
            if ($item.Count -ne 1) { throw [System.ArgumentException]::new("Artikal #$itemId nije pronađen.") }
            $unit = [string]$item[0].unit
            $minimumQuantity = if ($unit -eq 'kom') { [decimal]1 } else { [decimal]0.1 }
            $quantity = Get-BodyQuantity $line 'quantity' $minimumQuantity $unit
            if ($lines.ContainsKey([string]$itemId)) { throw [System.ArgumentException]::new('Svaki artikal može biti naveden samo jednom u nalogu.') }
            $lines[[string]$itemId] = $quantity
            $purchaseOrderItems[[string]$itemId] = $item[0]
        }
        if ($lines.Count -lt 1 -or $lines.Count -gt 200) { throw [System.ArgumentException]::new('Nalog mora sadržati od 1 do 200 različitih artikala.') }
        $now = [DateTimeOffset]::UtcNow.ToString('o')
        $orderNumber = [DateTime]::Now.ToString('yyyyMMdd', [Globalization.CultureInfo]::InvariantCulture)
        $sessionUser = Get-CurrentSessionUser $request
        $createdBy = [string]$sessionUser.username
        [WarehouseSqlite]::Execute('BEGIN IMMEDIATE;')
        try {
            [WarehouseSqlite]::Execute("INSERT INTO purchase_orders (order_number, created_by, created_at) VALUES ($(Get-SqlValue $orderNumber), $(Get-SqlValue $createdBy), $(Get-SqlValue $now));")
            $purchaseOrderId = [WarehouseSqlite]::LastInsertId()
            foreach ($key in $lines.Keys) {
                $itemId = [int]$key
                $item = $purchaseOrderItems[$key]
                $locationParts = New-Object System.Collections.Generic.List[string]
                foreach ($part in @([string]$item.row_code, [string]$item.shelf_code, [string]$item.level_code)) {
                    if (-not [string]::IsNullOrWhiteSpace($part)) { $locationParts.Add($part) }
                }
                $location = [string]::Join(' / ', $locationParts.ToArray())
                $quantity = ConvertTo-StockDecimal $lines[$key]
                [WarehouseSqlite]::Execute("INSERT INTO purchase_order_lines (order_id, item_id, sku, description, unit, warehouse_name, location, quantity) VALUES ($purchaseOrderId, $itemId, $(Get-SqlValue $item.sku), $(Get-SqlValue $item.description), $(Get-SqlValue $item.unit), $(Get-SqlValue $item.warehouse), $(Get-SqlValue $location), $(Get-SqlNumber $quantity));")
            }
            [WarehouseSqlite]::Execute('COMMIT;')
        }
        catch {
            try { [WarehouseSqlite]::Execute('ROLLBACK;') }
            catch { Write-Host "Purchase order rollback failed: $($_.Exception.Message)" -ForegroundColor Red }
            throw
        }
        Write-Json $response 201 @{ order = @{ id = $purchaseOrderId; order_number = $orderNumber; created_by = $createdBy; created_at = $now; line_count = $lines.Count } }
        return
    }

    if ($method -eq 'GET' -and $path -eq '/api/purchase-orders') {
        if (-not (Test-AdminSession $request)) { throw [System.ArgumentException]::new('Pregled naloga za porudžbinu dostupan je samo administratoru.') }
        $orders = Get-QueryRows 'SELECT id, order_number, created_by, created_at, (SELECT COUNT(*) FROM purchase_order_lines pol WHERE pol.order_id = po.id) AS line_count FROM purchase_orders po ORDER BY id DESC'
        $orderedItemIds = Get-QueryRows "SELECT DISTINCT pol.item_id FROM purchase_order_lines pol JOIN purchase_orders po ON po.id = pol.order_id WHERE NOT EXISTS (SELECT 1 FROM movements m WHERE m.item_id = pol.item_id AND m.kind = 'IN' AND m.created_at > po.created_at)"
        Write-Json $response 200 @{ orders = $orders; orderedItemIds = @($orderedItemIds | ForEach-Object { [int]$_.item_id }) }
        return
    }

    if ($method -eq 'GET' -and $path -match '^/api/purchase-orders/([0-9]+)$') {
        if (-not (Test-AdminSession $request)) { throw [System.ArgumentException]::new('Pregled naloga za porudžbinu dostupan je samo administratoru.') }
        $purchaseOrderId = 0
        if (-not [int]::TryParse($Matches[1], [ref]$purchaseOrderId) -or $purchaseOrderId -lt 1) {
            Write-Json $response 400 @{ error = 'Broj naloga nije ispravan.' }
            return
        }
        $purchaseOrder = Get-QueryRows "SELECT id, order_number, created_by, created_at FROM purchase_orders WHERE id = $purchaseOrderId"
        if ($purchaseOrder.Count -ne 1) {
            Write-Json $response 404 @{ error = 'Nalog za porudžbinu nije pronađen.' }
            return
        }
        $lines = Get-QueryRows "SELECT item_id, sku, description, unit, warehouse_name, location, quantity FROM purchase_order_lines WHERE order_id = $purchaseOrderId ORDER BY sku COLLATE NOCASE"
        Write-Json $response 200 @{ order = $purchaseOrder[0]; lines = $lines }
        return
    }

    if ($method -eq 'GET' -and $path -eq '/api/orders') {
        $orderFilter = '1 = 1'
        if ($request.QueryString['warehouseId'] -ne '__all__') {
            $warehouseId = Get-WarehouseId $request
            $orderFilter = "o.warehouse_id = $warehouseId OR EXISTS (SELECT 1 FROM order_lines related_line JOIN items related_item ON related_item.id = related_line.item_id WHERE related_line.order_id = o.id AND related_item.warehouse_id = $warehouseId)"
        }
        $orders = Get-QueryRows "SELECT o.id, o.work_order_number, o.created_by, o.is_read, o.created_at, COUNT(ol.item_id) AS line_count, ROUND(COALESCE(SUM(ol.quantity), 0), 1) AS unit_count, GROUP_CONCAT(DISTINCT w.name) AS warehouse_names FROM orders o JOIN order_lines ol ON ol.order_id = o.id JOIN items i ON i.id = ol.item_id JOIN warehouses w ON w.id = i.warehouse_id WHERE ($orderFilter) GROUP BY o.id ORDER BY o.id DESC LIMIT 100"
        Write-Json $response 200 @{ orders = $orders }
        return
    }

    if ($method -eq 'GET' -and $path -eq '/api/notifications') {
        if (-not (Test-AdminSession $request)) { Write-Json $response 200 @{ unreadOrders = 0 }; return }
        $count = Get-QueryRows 'SELECT COUNT(*) AS count FROM orders WHERE is_read = 0'
        Write-Json $response 200 @{ unreadOrders = [int]$count[0].count }
        return
    }

    if ($method -eq 'POST' -and $path -eq '/api/orders/read') {
        if (-not (Test-AdminSession $request)) { throw [System.ArgumentException]::new('Pristup je dozvoljen samo administratoru.') }
        [WarehouseSqlite]::Execute('UPDATE orders SET is_read = 1 WHERE is_read = 0;')
        Write-Json $response 200 @{ ok = $true }
        return
    }

    if ($method -eq 'GET' -and $path -eq '/api/movements') {
        $movementFilter = '1 = 1'
        if ($request.QueryString['warehouseId'] -ne '__all__') {
            $warehouseId = Get-WarehouseId $request
            $movementFilter = "m.warehouse_id = $warehouseId"
        }
        $movements = Get-QueryRows "SELECT m.id, m.kind, m.quantity, m.note, m.created_at, i.sku, i.description, i.unit, source_warehouse.name AS warehouse_name, o.id AS order_id, COALESCE(o.work_order_number, '') AS work_order_number FROM movements m JOIN items i ON i.id = m.item_id JOIN warehouses source_warehouse ON source_warehouse.id = m.warehouse_id LEFT JOIN orders o ON o.id = m.order_id WHERE $movementFilter ORDER BY m.id DESC LIMIT 500"
        Write-Json $response 200 @{ movements = $movements }
        return
    }

    if ($method -eq 'GET' -and ($path -eq '/api/export/stock.csv' -or $path -eq '/api/export/movements.csv')) {
        $exportAllWarehouses = $request.QueryString['warehouseId'] -eq '__all__' -and ($path -eq '/api/export/stock.csv' -or $path -eq '/api/export/movements.csv')
        if ($exportAllWarehouses) {
            $safeName = 'svi-magacini'
        }
        else {
            $warehouseId = Get-WarehouseId $request
            $warehouse = Get-QueryRows "SELECT name FROM warehouses WHERE id = $warehouseId"
            if ($warehouse.Count -ne 1) { throw [System.ArgumentException]::new('Warehouse not found.') }
            $safeName = [regex]::Replace([string]$warehouse[0].name, '[^A-Za-z0-9_-]+', '-').Trim('-')
        }
        if ($path -eq '/api/export/stock.csv') {
            if ($exportAllWarehouses) {
                $rows = Get-QueryRows (Get-StockSql -IncludeWarehouse)
            }
            else {
                $rows = Get-QueryRows (Get-StockSql "WHERE i.warehouse_id = $warehouseId")
            }
            foreach ($row in $rows) {
                if ([string]$row.unit -in @('kom', 'komad')) {
                    $row.stock = [long][Math]::Round([double]$row.stock, 0, [System.MidpointRounding]::AwayFromZero)
                }
            }
            $headers = @('sku', 'description', 'unit', 'category', 'row_code', 'shelf_code', 'level_code', 'stock')
            $quotedColumns = @('sku', 'description', 'unit', 'category', 'row_code', 'shelf_code', 'level_code')
            if ($exportAllWarehouses) {
                $headers = @('warehouse') + $headers
                $quotedColumns = @('warehouse') + $quotedColumns
            }
            Write-Csv $response "stanje-$safeName.csv" $headers $rows $quotedColumns
        }
        else {
            $fromDate = [string]$request.QueryString['from']
            $toDate = [string]$request.QueryString['to']
            if ($fromDate -and $toDate -and [string]::CompareOrdinal($fromDate, $toDate) -gt 0) {
                throw [System.ArgumentException]::new('Početni datum ne može biti posle krajnjeg datuma.')
            }

            $dateFilter = ''
            if ($fromDate) {
                $fromLocal = [DateTime]::MinValue
                if (-not [DateTime]::TryParseExact($fromDate, 'yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::AssumeLocal, [ref]$fromLocal)) {
                    throw [System.ArgumentException]::new('Početni datum nije ispravan.')
                }
                $fromUtc = [DateTimeOffset]($fromLocal.ToUniversalTime())
                $dateFilter += " AND m.created_at >= $(Get-SqlValue $fromUtc.ToString('o'))"
            }
            if ($toDate) {
                $toLocal = [DateTime]::MinValue
                if (-not [DateTime]::TryParseExact($toDate, 'yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::AssumeLocal, [ref]$toLocal)) {
                    throw [System.ArgumentException]::new('Krajnji datum nije ispravan.')
                }
                try { $toExclusiveLocal = $toLocal.AddDays(1) }
                catch { throw [System.ArgumentException]::new('Krajnji datum nije u podržanom opsegu.') }
                $toExclusiveUtc = [DateTimeOffset]($toExclusiveLocal.ToUniversalTime())
                $dateFilter += " AND m.created_at < $(Get-SqlValue $toExclusiveUtc.ToString('o'))"
            }
            $movementFilter = if ($exportAllWarehouses) { '1 = 1' } else { "m.warehouse_id = $warehouseId" }
            $rows = Get-QueryRows "SELECT w.name AS warehouse, m.created_at, CASE m.kind WHEN 'IN' THEN 'ULAZ' ELSE 'IZLAZ' END AS kind, i.sku, i.description, i.unit, m.quantity, m.note, COALESCE(m.order_id, '') AS order_id, COALESCE(o.work_order_number, '') AS work_order_number FROM movements m JOIN items i ON i.id = m.item_id JOIN warehouses w ON w.id = m.warehouse_id LEFT JOIN orders o ON o.id = m.order_id WHERE $movementFilter$dateFilter ORDER BY m.id DESC"
            $headers = @('created_at', 'kind', 'sku', 'description', 'unit', 'quantity', 'note', 'order_id', 'work_order_number')
            $quotedColumns = @('kind', 'sku', 'description', 'unit', 'quantity', 'note', 'work_order_number')
            if ($exportAllWarehouses) {
                $headers = @('warehouse') + $headers
                $quotedColumns = @('warehouse') + $quotedColumns
            }
            Write-Csv $response "prometi-$safeName.csv" $headers $rows $quotedColumns
        }
        return
    }

    Write-Json $response 404 @{ error = 'Unknown API route.' }
}

$listener = [LocalHttpServer]::new($script:Port, $script:HttpsCertificate)
try {
    $listener.Start()
}
catch {
    [WarehouseSqlite]::Close()
    throw "Cannot start the local server on port $script:Port. Check whether the port is available. $($_.Exception.Message)"
}

$addresses = $script:NetworkAddresses

Write-Host ''
Write-Host 'Warehouse is running over HTTPS. Open this address on a computer or phone on the same Wi-Fi network:' -ForegroundColor Green
foreach ($address in $addresses) {
    Write-Host "  https://${address}:$script:Port"
    Write-Host "  Install the trusted CA first (HTTP): http://${address}:$script:Port/magacin-ca.cer" -ForegroundColor Yellow
}
if (-not $addresses) {
    Write-Host "  https://localhost:$script:Port"
    Write-Host "  Install the trusted CA first (HTTP): http://localhost:$script:Port/magacin-ca.cer" -ForegroundColor Yellow
}
$existingAdmin = Get-QueryRows 'SELECT COUNT(*) AS count FROM administrators'
if ([int]$existingAdmin[0].count -eq 0) {
    Write-Host "One-time administrator setup code: $script:SetupCode" -ForegroundColor Yellow
}
Write-Host 'Press Ctrl+C to stop the server.' -ForegroundColor DarkGray

try {
    while ($listener.IsListening) {
        try { $context = $listener.GetContext() }
        catch {
            Write-Host "Invalid client request: $($_.Exception.Message)" -ForegroundColor DarkYellow
            continue
        }
        try {
            $path = $context.Request.Url.AbsolutePath
            if ($context.Request.Url.Scheme -eq 'https') {
                $context.Response.Headers['Strict-Transport-Security'] = 'max-age=31536000'
            }
            elseif ($path -eq '/magacin-ca.cer' -and $context.Request.HttpMethod -eq 'GET') {
                $context.Response.Headers['Content-Disposition'] = 'attachment; filename="magacin-ca.cer"'
                Write-Response $context.Response 200 ([System.IO.File]::ReadAllBytes((Join-Path $script:DataDirectory 'magacin-ca.cer'))) 'application/pkix-cert'
                continue
            }
            elseif ($context.Request.Url.Scheme -eq 'http') {
                $requestHost = $context.Request.Url.Host
                $allowedHost = $requestHost -eq 'localhost' -or
                    $requestHost -eq $env:COMPUTERNAME -or
                    $script:NetworkAddresses -contains $requestHost
                if (-not $allowedHost) {
                    Write-Json $context.Response 400 @{ error = 'Nepoznata adresa servera.' }
                    continue
                }
                $location = "https://${requestHost}:$script:Port$($context.Request.Url.PathAndQuery)"
                $context.Response.Headers['Location'] = $location
                Write-Response $context.Response 308 ([byte[]]@()) 'text/plain; charset=utf-8'
                continue
            }

            if ($path.StartsWith('/api/')) {
                Invoke-Api $context
                continue
            }

            if ($context.Request.HttpMethod -ne 'GET') {
                Write-Json $context.Response 405 @{ error = 'Metoda nije dozvoljena.' }
                continue
            }

            $file = switch ($path) {
                '/' { Join-Path $script:Root 'index.html'; break }
                '/app.js' { Join-Path $script:Root 'app.js'; break }
                '/styles.css' { Join-Path $script:Root 'styles.css'; break }
                '/qrcode-generator.js' { Join-Path $script:Root 'qrcode-generator.js'; break }
                '/jsqr.js' { Join-Path $script:Root 'jsqr.js'; break }
                default { $null }
            }
            if (-not $file -or -not (Test-Path -LiteralPath $file -PathType Leaf)) {
                Write-Json $context.Response 404 @{ error = 'File not found.' }
                continue
            }
            $contentType = if ($file.EndsWith('.html')) { 'text/html; charset=utf-8' } elseif ($file.EndsWith('.css')) { 'text/css; charset=utf-8' } else { 'text/javascript; charset=utf-8' }
            Write-Response $context.Response 200 ([System.IO.File]::ReadAllBytes($file)) $contentType
        }
        catch {
            $exception = $_.Exception
            $status = if ($exception -is [System.ArgumentException]) { 400 } else { 500 }
            $message = if ($status -eq 400) { $exception.Message } else { 'Application error. Please try again.' }
            Write-Host "[$([DateTimeOffset]::Now.ToString('s'))] $($exception.Message)" -ForegroundColor Red
            if (-not $context.Response.OutputStream.CanWrite) { continue }
            try { Write-Json $context.Response $status @{ error = $message } } catch { Write-Host 'Could not send an error response to the client.' -ForegroundColor Red }
        }
    }
}
finally {
    $listener.Stop()
    $listener.Close()
    [WarehouseSqlite]::Close()
}
