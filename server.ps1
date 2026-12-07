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
    row_code TEXT NOT NULL DEFAULT '',
    shelf_code TEXT NOT NULL DEFAULT '',
    level_code TEXT NOT NULL DEFAULT '',
    created_at TEXT NOT NULL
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
    quantity INTEGER NOT NULL CHECK (quantity > 0),
    PRIMARY KEY (order_id, item_id)
);
CREATE TABLE IF NOT EXISTS movements (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    warehouse_id INTEGER NOT NULL REFERENCES warehouses(id),
    item_id INTEGER NOT NULL REFERENCES items(id),
    kind TEXT NOT NULL CHECK (kind IN ('IN', 'OUT')),
    quantity INTEGER NOT NULL CHECK (quantity > 0),
    note TEXT NOT NULL DEFAULT '',
    order_id INTEGER REFERENCES orders(id),
    created_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_items_warehouse ON items(warehouse_id);
CREATE INDEX IF NOT EXISTS idx_movements_warehouse_date ON movements(warehouse_id, created_at DESC);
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

function Get-StockSql([string]$WarehouseClause = '') {
    return @"
SELECT i.id, i.warehouse_id, i.category_id, COALESCE(c.name, '') AS category,
       i.sku, i.description, i.row_code, i.shelf_code, i.level_code, i.created_at,
       COALESCE(SUM(CASE WHEN m.kind = 'IN' THEN m.quantity WHEN m.kind = 'OUT' THEN -m.quantity ELSE 0 END), 0) AS stock
FROM items i
LEFT JOIN categories c ON c.id = i.category_id
LEFT JOIN movements m ON m.item_id = i.id
$WarehouseClause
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
        $script:SessionUsers[$token] = $username
        Set-SessionCookie $response $token ($request.Url.Scheme -eq 'https')
        Write-Json $response 201 @{ ok = $true }
        return
    }

    if ($method -eq 'POST' -and $path -eq '/api/login') {
        $body = Get-RequestBody $request
        $username = ([string]$body.username).Trim()
        $user = Get-QueryRows "SELECT username, password_salt, password_hash FROM administrators WHERE username = $(Get-SqlValue $username)"
        if ($user.Count -ne 1) { throw [System.ArgumentException]::new('Incorrect username or password.') }
        $hash = [WarehouseSqlite]::HashPassword([string]$body.password, [string]$user[0].password_salt)
        if (-not [WarehouseSqlite]::ConstantTimeEquals($hash, [string]$user[0].password_hash)) {
            throw [System.ArgumentException]::new('Incorrect username or password.')
        }
        $token = [WarehouseSqlite]::NewToken()
        $script:Sessions[$token] = [DateTimeOffset]::UtcNow.AddHours(12)
        $script:SessionUsers[$token] = $username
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
        $warehouses = Get-QueryRows 'SELECT id, name, created_at FROM warehouses ORDER BY name COLLATE NOCASE'
        $categories = Get-QueryRows 'SELECT id, name FROM categories ORDER BY name COLLATE NOCASE'
        $items = Get-QueryRows (Get-StockSql)
        $sessionToken = Get-SessionToken $request
        Write-Json $response 200 @{ username = $script:SessionUsers[$sessionToken]; warehouses = $warehouses; categories = $categories; items = $items }
        return
    }

    if ($method -eq 'POST' -and $path -eq '/api/warehouses') {
        $body = Get-RequestBody $request
        $name = ([string]$body.name).Trim()
        if ($name.Length -lt 2 -or $name.Length -gt 80) { throw [System.ArgumentException]::new('Warehouse name must be 2 to 80 characters long.') }
        $now = [DateTimeOffset]::UtcNow.ToString('o')
        [WarehouseSqlite]::Execute("INSERT INTO warehouses (name, created_at) VALUES ($(Get-SqlValue $name), $(Get-SqlValue $now));")
        Write-Json $response 201 @{ id = [WarehouseSqlite]::LastInsertId(); name = $name }
        return
    }

    if ($method -eq 'POST' -and $path -eq '/api/categories') {
        $body = Get-RequestBody $request
        $name = ([string]$body.name).Trim()
        if ($name.Length -lt 2 -or $name.Length -gt 80) { throw [System.ArgumentException]::new('Category name must be 2 to 80 characters long.') }
        [WarehouseSqlite]::Execute("INSERT INTO categories (name) VALUES ($(Get-SqlValue $name));")
        Write-Json $response 201 @{ id = [WarehouseSqlite]::LastInsertId(); name = $name }
        return
    }

    if ($method -eq 'POST' -and $path -eq '/api/items') {
        $body = Get-RequestBody $request
        $warehouseId = Get-BodyNumber $body 'warehouseId'
        $sku = ([string]$body.sku).Trim()
        $description = ([string]$body.description).Trim()
        if ($sku -notmatch '^[A-Za-z0-9._/-]{1,60}$') { throw [System.ArgumentException]::new('Code must contain 1 to 60 letters, digits, dots, dashes or slashes.') }
        if ($description.Length -lt 2 -or $description.Length -gt 240) { throw [System.ArgumentException]::new('Description must be 2 to 240 characters long.') }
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
        $sql = "INSERT INTO items (warehouse_id, category_id, sku, description, row_code, shelf_code, level_code, created_at) VALUES ($warehouseId, $categoryId, $(Get-SqlValue $sku), $(Get-SqlValue $description), $(Get-SqlValue $row), $(Get-SqlValue $shelf), $(Get-SqlValue $level), $(Get-SqlValue $now));"
        [WarehouseSqlite]::Execute($sql)
        Write-Json $response 201 @{ id = [WarehouseSqlite]::LastInsertId(); sku = $sku }
        return
    }

    if ($method -eq 'POST' -and $path -eq '/api/receipts') {
        $body = Get-RequestBody $request
        $itemId = Get-BodyNumber $body 'itemId'
        $quantity = Get-BodyNumber $body 'quantity'
        $allWarehouses = [string]$body.warehouseId -eq '__all__'
        if ($allWarehouses) {
            $items = Get-QueryRows "SELECT id, warehouse_id FROM items WHERE id = $itemId"
            if ($items.Count -ne 1) { throw [System.ArgumentException]::new('Item not found in any warehouse.') }
        }
        else {
            $warehouseId = Get-BodyNumber $body 'warehouseId'
            $items = Get-QueryRows "SELECT id, warehouse_id FROM items WHERE id = $itemId AND warehouse_id = $warehouseId"
            if ($items.Count -ne 1) { throw [System.ArgumentException]::new('Item not found in the selected warehouse.') }
        }
        $sourceWarehouseId = [int]$items[0].warehouse_id
        $now = [DateTimeOffset]::UtcNow.ToString('o')
        $note = ([string]$body.note).Trim()
        [WarehouseSqlite]::Execute("INSERT INTO movements (warehouse_id, item_id, kind, quantity, note, created_at) VALUES ($sourceWarehouseId, $itemId, 'IN', $quantity, $(Get-SqlValue $note), $(Get-SqlValue $now));")
        Write-Json $response 201 @{ ok = $true }
        return
    }

    if ($method -eq 'POST' -and $path -eq '/api/orders') {
        $body = Get-RequestBody $request
        $warehouseId = Get-BodyNumber $body 'warehouseId'
        $workOrderNumber = ([string]$body.workOrderNumber).Trim()
        if ($workOrderNumber.Length -lt 1 -or $workOrderNumber.Length -gt 80) { throw [System.ArgumentException]::new('Broj radnog naloga je obavezan i ne može biti duži od 80 znakova.') }
        $lines = @{}
        $orderItems = @{}
        if ($null -eq $body.items) { throw [System.ArgumentException]::new('An order must include at least one item.') }
        foreach ($line in $body.items) {
            $itemId = Get-BodyNumber $line 'itemId'
            $quantity = Get-BodyNumber $line 'quantity'
            if ($lines.ContainsKey([string]$itemId)) { throw [System.ArgumentException]::new('Each item may only appear once in an order.') }
            $lines[[string]$itemId] = $quantity
        }
        if ($lines.Count -eq 0 -or $lines.Count -gt 200) { throw [System.ArgumentException]::new('An order must include 1 to 200 distinct items.') }
        $now = [DateTimeOffset]::UtcNow.ToString('o')
        [WarehouseSqlite]::Execute('BEGIN IMMEDIATE;')
        try {
            foreach ($key in $lines.Keys) {
                $itemId = [int]$key
                $item = Get-QueryRows ((Get-StockSql "WHERE i.id = $itemId"))
                if ($item.Count -ne 1) { throw [System.ArgumentException]::new("Item #$itemId not found in any warehouse.") }
                if ([int]$item[0].stock -lt [int]$lines[$key]) { throw [System.ArgumentException]::new("Insufficient stock for $($item[0].sku). Available: $($item[0].stock).") }
                $orderItems[$key] = $item[0]
            }
            [WarehouseSqlite]::Execute("INSERT INTO orders (warehouse_id, work_order_number, created_at) VALUES ($warehouseId, $(Get-SqlValue $workOrderNumber), $(Get-SqlValue $now));")
            $orderId = [WarehouseSqlite]::LastInsertId()
            foreach ($key in $lines.Keys) {
                $itemId = [int]$key
                $quantity = [int]$lines[$key]
                $sourceWarehouseId = [int]$orderItems[$key].warehouse_id
                [WarehouseSqlite]::Execute("INSERT INTO order_lines (order_id, item_id, quantity) VALUES ($orderId, $itemId, $quantity);")
                $orderNote = "Order #$orderId"
                [WarehouseSqlite]::Execute("INSERT INTO movements (warehouse_id, item_id, kind, quantity, note, order_id, created_at) VALUES ($sourceWarehouseId, $itemId, 'OUT', $quantity, $(Get-SqlValue $orderNote), $orderId, $(Get-SqlValue $now));")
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

    if ($method -eq 'GET' -and $path -eq '/api/orders') {
        $orderFilter = '1 = 1'
        if ($request.QueryString['warehouseId'] -ne '__all__') {
            $warehouseId = Get-WarehouseId $request
            $orderFilter = "o.warehouse_id = $warehouseId OR EXISTS (SELECT 1 FROM order_lines related_line JOIN items related_item ON related_item.id = related_line.item_id WHERE related_line.order_id = o.id AND related_item.warehouse_id = $warehouseId)"
        }
        $orders = Get-QueryRows "SELECT o.id, o.work_order_number, o.created_at, COUNT(ol.item_id) AS line_count, COALESCE(SUM(ol.quantity), 0) AS unit_count, GROUP_CONCAT(DISTINCT w.name) AS warehouse_names FROM orders o JOIN order_lines ol ON ol.order_id = o.id JOIN items i ON i.id = ol.item_id JOIN warehouses w ON w.id = i.warehouse_id WHERE ($orderFilter) GROUP BY o.id ORDER BY o.id DESC LIMIT 100"
        Write-Json $response 200 @{ orders = $orders }
        return
    }

    if ($method -eq 'GET' -and $path -eq '/api/movements') {
        $movementFilter = '1 = 1'
        if ($request.QueryString['warehouseId'] -ne '__all__') {
            $warehouseId = Get-WarehouseId $request
            $movementFilter = "m.warehouse_id = $warehouseId"
        }
        $movements = Get-QueryRows "SELECT m.id, m.kind, m.quantity, m.note, m.created_at, i.sku, i.description, source_warehouse.name AS warehouse_name, o.id AS order_id, COALESCE(o.work_order_number, '') AS work_order_number FROM movements m JOIN items i ON i.id = m.item_id JOIN warehouses source_warehouse ON source_warehouse.id = m.warehouse_id LEFT JOIN orders o ON o.id = m.order_id WHERE $movementFilter ORDER BY m.id DESC LIMIT 500"
        Write-Json $response 200 @{ movements = $movements }
        return
    }

    if ($method -eq 'GET' -and ($path -eq '/api/export/stock.csv' -or $path -eq '/api/export/movements.csv')) {
        $exportAllWarehouses = $path -eq '/api/export/movements.csv' -and $request.QueryString['warehouseId'] -eq '__all__'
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
            $rows = Get-QueryRows (Get-StockSql "WHERE i.warehouse_id = $warehouseId")
            Write-Csv $response "stanje-$safeName.csv" @('sku', 'description', 'category', 'row_code', 'shelf_code', 'level_code', 'stock') $rows @('sku', 'description', 'category', 'row_code', 'shelf_code', 'level_code')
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
            $rows = Get-QueryRows "SELECT w.name AS warehouse, m.created_at, CASE m.kind WHEN 'IN' THEN 'ULAZ' ELSE 'IZLAZ' END AS kind, i.sku, i.description, m.quantity, m.note, COALESCE(m.order_id, '') AS order_id, COALESCE(o.work_order_number, '') AS work_order_number FROM movements m JOIN items i ON i.id = m.item_id JOIN warehouses w ON w.id = m.warehouse_id LEFT JOIN orders o ON o.id = m.order_id WHERE $movementFilter$dateFilter ORDER BY m.id DESC"
            $headers = @('created_at', 'kind', 'sku', 'description', 'quantity', 'note', 'order_id', 'work_order_number')
            $quotedColumns = @('kind', 'sku', 'description', 'quantity', 'note', 'work_order_number')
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
