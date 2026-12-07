<#
.SYNOPSIS
    Secrets of the runtime-diagnostics skill in the Windows Credential Manager (generic credentials,
    target "runtime-diagnostics:<name>", visible in Control Panel > Credential Manager > Windows Credentials).

.DESCRIPTION
    Dot-source it to get Get-RdSecret / Set-RdSecret / Remove-RdSecret / Test-RdSecret, or run it:
      secrets.ps1 get <name>              writes the secret to standard output (for launch.sh under Git Bash)
      secrets.ps1 set <name> [user]       reads the secret from standard input (never from the command line)
      secrets.ps1 remove <name>
      secrets.ps1 exists <name>           exit code 0 when it exists
    Windows PowerShell 5.1 and PowerShell 7.
#>
# Parameter names are unusual on purpose: dot-sourcing assigns them in the caller's scope.
param([string]$RdSecretAction, [string]$RdSecretName, [string]$RdSecretUser = '')

if (-not ('RdCredential' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;
public static class RdCredential {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct CREDENTIAL {
        public int Flags; public int Type; public string TargetName; public string Comment;
        public System.Runtime.InteropServices.ComTypes.FILETIME LastWritten;
        public int CredentialBlobSize; public IntPtr CredentialBlob; public int Persist;
        public int AttributeCount; public IntPtr Attributes; public string TargetAlias; public string UserName;
    }
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool CredReadW(string target, int type, int flags, out IntPtr credential);
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool CredWriteW(ref CREDENTIAL credential, int flags);
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool CredDeleteW(string target, int type, int flags);
    [DllImport("advapi32.dll")]
    static extern void CredFree(IntPtr buffer);
    const int GENERIC = 1, PERSIST_LOCAL_MACHINE = 2, NOT_FOUND = 1168;

    public static string Read(string target) {
        IntPtr p;
        if (!CredReadW(target, GENERIC, 0, out p)) {
            int e = Marshal.GetLastWin32Error();
            if (e == NOT_FOUND) return null;
            throw new System.ComponentModel.Win32Exception(e);
        }
        try {
            CREDENTIAL c = (CREDENTIAL)Marshal.PtrToStructure(p, typeof(CREDENTIAL));
            return c.CredentialBlobSize == 0 ? "" : Marshal.PtrToStringUni(c.CredentialBlob, c.CredentialBlobSize / 2);
        } finally { CredFree(p); }
    }
    public static void Write(string target, string user, string secret) {
        byte[] blob = Encoding.Unicode.GetBytes(secret);
        if (blob.Length > 5 * 512) throw new ArgumentException("secret longer than 1280 characters");
        CREDENTIAL c = new CREDENTIAL();
        c.Type = GENERIC; c.TargetName = target; c.UserName = user; c.Persist = PERSIST_LOCAL_MACHINE;
        c.Comment = "runtime-diagnostics skill";
        c.CredentialBlobSize = blob.Length;
        c.CredentialBlob = Marshal.AllocHGlobal(blob.Length);
        try {
            Marshal.Copy(blob, 0, c.CredentialBlob, blob.Length);
            if (!CredWriteW(ref c, 0)) throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
        } finally {
            for (int i = 0; i < blob.Length; i++) { Marshal.WriteByte(c.CredentialBlob, i, 0); blob[i] = 0; }
            Marshal.FreeHGlobal(c.CredentialBlob);
        }
    }
    public static bool Delete(string target) {
        if (CredDeleteW(target, GENERIC, 0)) return true;
        int e = Marshal.GetLastWin32Error();
        if (e == NOT_FOUND) return false;
        throw new System.ComponentModel.Win32Exception(e);
    }
}
'@
}

function Get-RdSecretTarget([string]$name) { "runtime-diagnostics:$name" }
function Get-RdSecret([string]$name) { [RdCredential]::Read((Get-RdSecretTarget $name)) }
function Set-RdSecret([string]$name, [string]$secret, [string]$user = '') {
    if (-not $secret) { throw "empty secret for $name" }
    [RdCredential]::Write((Get-RdSecretTarget $name), $user, $secret)
}
function Remove-RdSecret([string]$name) { [void][RdCredential]::Delete((Get-RdSecretTarget $name)) }
function Test-RdSecret([string]$name) { $null -ne (Get-RdSecret $name) }

if ($RdSecretAction) {
    $ErrorActionPreference = 'Stop'
    if (-not $RdSecretName) { throw 'name is required' }
    switch ($RdSecretAction) {
        'get' {
            $s = Get-RdSecret $RdSecretName
            if ($null -eq $s) { [Console]::Error.WriteLine("no secret runtime-diagnostics:$RdSecretName"); exit 1 }
            [Console]::Out.Write($s)
        }
        'set' {
            $s = [Console]::In.ReadToEnd() -replace '\r?\n$', ''
            Set-RdSecret $RdSecretName $s $RdSecretUser
        }
        'remove' { Remove-RdSecret $RdSecretName }
        'exists' { if (Test-RdSecret $RdSecretName) { exit 0 } else { exit 1 } }
        default { throw "unknown action: $RdSecretAction (get, set, remove, exists)" }
    }
}
