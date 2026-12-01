/* Sonic R - Unified Multi-Platform Autosplitter
   Supports Sonic R (PC 2004 / Mod Manager) and Sonic Gems Collection (Dolphin / PCSX2).
   See README.md for setup instructions, supported regions, and timing behavior.

Credits:
- Original Sonic R PC Autosplitter started by Daily and later edited and published by IDGeek121
- Multi-platform support, emulator RAM detection, region handling, and unified timing logic by janrl16
*/

state("SonicR") {}
state("Dolphin") {}
state("pcsx2-qt") {}
state("pcsx2") {}

startup
{
    settings.Add("retry_start", false, "Start on Retry (Pause Menu)");

    // Timing state:
    // 0 = idle / LiveSplit not running
    // 1 = run started, waiting for loading/countdown
    // 2 = startCountdown above zero was observed
    // 3 = race IGT is actively accumulating
    vars.raceTimingState = 0;

    vars.timerCount = 0L;
    vars.storedTime = TimeSpan.Zero;
    vars.displayedGameTime = TimeSpan.Zero;
    vars.stableGameTime = TimeSpan.Zero;
    vars.lapTotal = 0;
    vars.oldLapTotal = 0;

    vars.startRequested = false;
    vars.splitRequested = false;
    vars.resetRequested = false;
    vars.splitDone = false;

    vars.platform = "";
    vars.found = false;
    vars.watchers = null;
    vars.ramBase = IntPtr.Zero;
    vars.lastScanTime = DateTime.MinValue;
    vars.expectedGameId = "";
    vars.hasStartCountdown = false;
    vars.swapLapEndian = false;
    vars.detectedPS2Region = "Unknown";

    vars.SwapEndian16 = (Func<ushort, ushort>)((ushort value) =>
    {
        return (ushort)(((value & 0xFF00) >> 8) | ((value & 0x00FF) << 8));
    });

    vars.IsSonicGemsPS2ProductCode = (Func<string, bool>)((string signature) =>
    {
        if (signature == null)
            return false;

        return signature.StartsWith("SLES-53350") ||
               signature.StartsWith("SLPM-66074") ||
               signature.StartsWith("SLKA-25308");
    });

    vars.GetPS2RegionName = (Func<string, string>)((string signature) =>
    {
        if (signature == null)
            return "Unknown";
        if (signature.StartsWith("SLES-53350"))
            return "PAL (SLES-53350)";
        if (signature.StartsWith("SLPM-66074"))
            return "NTSC-J (SLPM-66074)";
        if (signature.StartsWith("SLKA-25308"))
            return "Korea (SLKA-25308)";
        return "Unknown";
    });

    vars.ResolvePCSX2EEMemBase = (Func<Process, IntPtr>)((Process proc) =>
    {
        try
        {
            if (proc == null || proc.HasExited)
                return IntPtr.Zero;

            ProcessModule mainMod = null;
            try
            {
                mainMod = proc.MainModule;
            }
            catch
            {
                mainMod = null;
            }

            if (mainMod == null || mainMod.BaseAddress == IntPtr.Zero)
                return IntPtr.Zero;

            long modBase = mainMod.BaseAddress.ToInt64();

            // Read DOS header: e_lfanew is located at offset 0x3C
            byte[] dosHeader = proc.ReadBytes((IntPtr)modBase, 0x40);
            if (dosHeader == null || dosHeader.Length < 0x40)
                return IntPtr.Zero;

            // Verify "MZ" signature
            if (dosHeader[0] != (byte)'M' || dosHeader[1] != (byte)'Z')
                return IntPtr.Zero;

            int peHeaderOffset = BitConverter.ToInt32(dosHeader, 0x3C);
            if (peHeaderOffset <= 0 || peHeaderOffset > 0x10000)
                return IntPtr.Zero;

            // Read PE signature ("PE\0\0") + FileHeader (20 bytes) + OptionalHeader (up to DataDirectory[0])
            byte[] peBuf = proc.ReadBytes((IntPtr)(modBase + peHeaderOffset), 0x120);
            if (peBuf == null || peBuf.Length < 0x120)
                return IntPtr.Zero;

            if (peBuf[0] != (byte)'P' || peBuf[1] != (byte)'E' || peBuf[2] != 0 || peBuf[3] != 0)
                return IntPtr.Zero;

            ushort magic = BitConverter.ToUInt16(peBuf, 0x18);
            int exportDirRvaOffset;

            if (magic == 0x020B) // PE32+ (64-bit)
                exportDirRvaOffset = 0x88;
            else if (magic == 0x010B) // PE32 (32-bit)
                exportDirRvaOffset = 0x78;
            else
                return IntPtr.Zero;

            if (peBuf.Length < exportDirRvaOffset + 8)
                return IntPtr.Zero;

            uint exportRva = BitConverter.ToUInt32(peBuf, exportDirRvaOffset);
            uint exportSize = BitConverter.ToUInt32(peBuf, exportDirRvaOffset + 4);
            if (exportRva == 0 || exportSize == 0)
                return IntPtr.Zero;

            // Read IMAGE_EXPORT_DIRECTORY (40 bytes)
            byte[] expDir = proc.ReadBytes((IntPtr)(modBase + exportRva), 40);
            if (expDir == null || expDir.Length < 40)
                return IntPtr.Zero;

            uint numberOfNames = BitConverter.ToUInt32(expDir, 24);
            uint addressOfFunctionsRva = BitConverter.ToUInt32(expDir, 28);
            uint addressOfNamesRva = BitConverter.ToUInt32(expDir, 32);
            uint addressOfNameOrdinalsRva = BitConverter.ToUInt32(expDir, 36);

            if (numberOfNames == 0 || numberOfNames > 20000 ||
                addressOfFunctionsRva == 0 || addressOfNamesRva == 0 || addressOfNameOrdinalsRva == 0)
                return IntPtr.Zero;

            byte[] namesBuf = proc.ReadBytes((IntPtr)(modBase + addressOfNamesRva), (int)(numberOfNames * 4));
            byte[] ordinalsBuf = proc.ReadBytes((IntPtr)(modBase + addressOfNameOrdinalsRva), (int)(numberOfNames * 2));
            if (namesBuf == null || ordinalsBuf == null)
                return IntPtr.Zero;

            for (uint i = 0; i < numberOfNames; i++)
            {
                uint nameRva = BitConverter.ToUInt32(namesBuf, (int)(i * 4));
                if (nameRva == 0)
                    continue;

                byte[] nameBytes = proc.ReadBytes((IntPtr)(modBase + nameRva), 16);
                if (nameBytes == null)
                    continue;

                int nulIdx = Array.IndexOf(nameBytes, (byte)0);
                int len = nulIdx >= 0 ? nulIdx : nameBytes.Length;
                string symName = System.Text.Encoding.ASCII.GetString(nameBytes, 0, len);

                if (symName == "EEmem")
                {
                    ushort ordinal = BitConverter.ToUInt16(ordinalsBuf, (int)(i * 2));
                    byte[] funcRvaBytes = proc.ReadBytes((IntPtr)(modBase + addressOfFunctionsRva + ordinal * 4), 4);
                    if (funcRvaBytes == null || funcRvaBytes.Length < 4)
                        return IntPtr.Zero;

                    uint funcRva = BitConverter.ToUInt32(funcRvaBytes, 0);
                    if (funcRva == 0)
                        return IntPtr.Zero;

                    IntPtr eeMemPtrAddr = (IntPtr)(modBase + funcRva);
                    if (magic == 0x020B)
                        return (IntPtr)proc.ReadValue<long>(eeMemPtrAddr);
                    else
                        return (IntPtr)proc.ReadValue<uint>(eeMemPtrAddr);
                }
            }

            return IntPtr.Zero;
        }
        catch
        {
            return IntPtr.Zero;
        }
    });

    vars.ResetRunTiming = (Action)(() =>
    {
        vars.timerCount = 0L;
        vars.storedTime = TimeSpan.Zero;
        vars.displayedGameTime = TimeSpan.Zero;
        vars.stableGameTime = TimeSpan.Zero;
        vars.oldLapTotal = vars.lapTotal;
        vars.raceTimingState = 1;
        vars.splitDone = false;
        vars.raceSessionActive = false;
    });

    vars.CommitRaceTime = (Action)(() =>
    {
        long centiseconds = ((long)vars.timerCount * 100L) / 60L;
        vars.storedTime += TimeSpan.FromMilliseconds(centiseconds * 10L);
        vars.timerCount = 0L;
        vars.displayedGameTime = vars.storedTime;
        if (vars.displayedGameTime > vars.stableGameTime)
            vars.stableGameTime = vars.displayedGameTime;
        vars.oldLapTotal = vars.lapTotal;
        vars.raceTimingState = 1;
    });

    vars.PublishGameTime = (Action)(() =>
    {
        long centiseconds = ((long)vars.timerCount * 100L) / 60L;
        vars.displayedGameTime = vars.storedTime +
            TimeSpan.FromMilliseconds(centiseconds * 10L);
        if (vars.displayedGameTime > vars.stableGameTime)
            vars.stableGameTime = vars.displayedGameTime;
    });
}

init
{
    vars.ramBase = IntPtr.Zero;
    vars.watchers = null;
    vars.found = false;
    vars.lastScanTime = DateTime.MinValue;
    vars.expectedGameId = "";
    vars.hasStartCountdown = false;
    vars.swapLapEndian = false;
    vars.detectedPS2Region = "Unknown";

    vars.timerCount = 0L;
    vars.storedTime = TimeSpan.Zero;
    vars.displayedGameTime = TimeSpan.Zero;
    vars.stableGameTime = TimeSpan.Zero;
    vars.lapTotal = 0;
    vars.oldLapTotal = 0;
    vars.raceTimingState = 0;
    vars.startRequested = false;
    vars.splitRequested = false;
    vars.resetRequested = false;
    vars.splitDone = false;

    string processName = "";
    try
    {
        if (game != null && !game.HasExited)
            processName = game.ProcessName.ToLowerInvariant();
    }
    catch
    {
        processName = "";
    }

    if (processName.Contains("sonicr"))
        vars.platform = "PC";
    else if (processName.Contains("dolphin"))
        vars.platform = "Dolphin";
    else if (processName.Contains("pcsx2"))
        vars.platform = "PCSX2";
    else
        vars.platform = "";
}

exit
{
    vars.timerCount = 0L;
    vars.storedTime = TimeSpan.Zero;
    vars.displayedGameTime = TimeSpan.Zero;
    vars.stableGameTime = TimeSpan.Zero;
    vars.lapTotal = 0;
    vars.oldLapTotal = 0;
    vars.raceTimingState = 0;
    vars.startRequested = false;
    vars.splitRequested = false;
    vars.resetRequested = false;
    vars.splitDone = false;
    vars.raceSessionActive = false;
    vars.found = false;
    vars.watchers = null;
    vars.hasStartCountdown = false;
}

update
{
    try
    {
        vars.startRequested = false;
        vars.splitRequested = false;
        vars.resetRequested = false;

        if (game == null)
            return false;

        try
        {
            if (game.HasExited)
                return false;
        }
        catch
        {
            return false;
        }

        if (!vars.found)
        {
            if (vars.platform == "PC")
            {
                try
                {
                    var module = game.MainModule;
                    if (module == null || module.BaseAddress == IntPtr.Zero)
                        return false;

                    IntPtr baseAddress = module.BaseAddress;
                    vars.watchers = new MemoryWatcherList
                    {
                        new MemoryWatcher<ushort>(baseAddress + 0x3B73D8) { Name = "lap1" },
                        new MemoryWatcher<ushort>(baseAddress + 0x3B73DC) { Name = "lap2" },
                        new MemoryWatcher<ushort>(baseAddress + 0x3B73E0) { Name = "lap3" },
                        new MemoryWatcher<byte>(baseAddress + 0x3B73E6) { Name = "lapCounter" },
                        new MemoryWatcher<uint>(baseAddress + 0x334A2C) { Name = "startCountdown" },
                        new MemoryWatcher<int>(baseAddress + 0x35465C) { Name = "raceFlowState" },
                        new MemoryWatcher<byte>(baseAddress + 0x0B5328) { Name = "playerReady" },
                        new MemoryWatcher<byte>(baseAddress + 0x3529B4) { Name = "menuProgression" },
                        new MemoryWatcher<byte>(baseAddress + 0x33569C) { Name = "transitionState" },
                        new MemoryWatcher<byte>(baseAddress + 0x353658) { Name = "pauseSelection" },
                        new MemoryWatcher<byte>(baseAddress + 0x33604C) { Name = "inDemo" },
                        new MemoryWatcher<byte>(baseAddress + 0x45DF28) { Name = "activeRacers" }
                    };

                    vars.hasStartCountdown = true;
                    vars.swapLapEndian = false;
                    vars.found = true;
                    vars.raceTimingState = 0;
                    return false;
                }
                catch
                {
                    vars.watchers = null;
                    return false;
                }
            }
            else if (vars.platform == "Dolphin")
            {
                if ((DateTime.Now - vars.lastScanTime).TotalMilliseconds < 4000)
                    return false;
                vars.lastScanTime = DateTime.Now;

                try
                {
                    var candidatePages = game.MemoryPages(true).Where(page =>
                        page.Type == MemPageType.MEM_MAPPED &&
                        page.State == MemPageState.MEM_COMMIT &&
                        page.Protect == MemPageProtect.PAGE_READWRITE &&
                        (ulong)page.RegionSize == 0x2000000
                    ).ToList();

                    if (candidatePages == null || candidatePages.Count == 0)
                        return false;

                    IntPtr matchedBase = IntPtr.Zero;
                    string matchedGameId = "";

                    foreach (var page in candidatePages)
                    {
                        if (page.BaseAddress == IntPtr.Zero)
                            continue;

                        byte[] idBytes = game.ReadBytes(page.BaseAddress, 6);
                        if (idBytes == null || idBytes.Length < 6)
                            continue;

                        string gid = System.Text.Encoding.ASCII.GetString(idBytes)
                            .Trim('\0', ' ', '\r', '\n');

                        if (gid == "G2XE8P" || gid == "G2XP8P" || gid == "G2XJ8P")
                        {
                            matchedBase = page.BaseAddress;
                            matchedGameId = gid;
                            break;
                        }
                    }

                    if (matchedBase == IntPtr.Zero || string.IsNullOrEmpty(matchedGameId))
                        return false;

                    uint lap1Offset = 0;
                    uint lap2Offset = 0;
                    uint lap3Offset = 0;
                    uint lapCounterOffset = 0;
                    uint startCountdownOffset = 0;
                    uint raceFlowStateOffset = 0;
                    uint playerReadyOffset = 0;
                    uint menuProgressionOffset = 0;
                    uint transitionStateOffset = 0;
                    uint pauseSelectionOffset = 0;
                    uint inDemoOffset = 0;
                    uint activeRacersOffset = 0;

                    if (matchedGameId == "G2XE8P")
                    {
                        lap1Offset = 0x39F972;
                        lap2Offset = 0x39F976;
                        lap3Offset = 0x39F97A;
                        lapCounterOffset = 0x39F97F;
                        startCountdownOffset = 0x48AF7F;
                        raceFlowStateOffset = 0x48AF70;
                        playerReadyOffset = 0xE74B27;
                        menuProgressionOffset = 0x3C6D1F;
                        transitionStateOffset = 0x48AF33;
                        pauseSelectionOffset = 0x3A403B;
                        inDemoOffset = 0x48AEC7;
                        activeRacersOffset = 0x48AD23;
                    }
                    else if (matchedGameId == "G2XP8P")
                    {
                        lap1Offset = 0x39FA32;
                        lap2Offset = 0x39FA36;
                        lap3Offset = 0x39FA3A;
                        lapCounterOffset = 0x39FA3F;
                        startCountdownOffset = 0x48B03F;
                        raceFlowStateOffset = 0x48B030;
                        playerReadyOffset = 0xE92BE7;
                        menuProgressionOffset = 0x3C6DDF;
                        transitionStateOffset = 0x48AFF3;
                        pauseSelectionOffset = 0x3A40FB;
                        inDemoOffset = 0x48AF87;
                        activeRacersOffset = 0x48ADE3;
                    }
                    else if (matchedGameId == "G2XJ8P")
                    {
                        lap1Offset = 0x39F7F2;
                        lap2Offset = 0x39F7F6;
                        lap3Offset = 0x39F7FA;
                        lapCounterOffset = 0x39F7FF;
                        startCountdownOffset = 0x48ADDF;
                        raceFlowStateOffset = 0x48ADD0;
                        playerReadyOffset = 0x48AD2F;
                        menuProgressionOffset = 0x3C6B9F;
                        transitionStateOffset = 0x48AD93;
                        pauseSelectionOffset = 0x3A3EBB;
                        inDemoOffset = 0x48AD27;
                        activeRacersOffset = 0x48AB83;
                    }
                    else
                    {
                        return false;
                    }

                    if (raceFlowStateOffset == 0)
                        return false;

                    vars.watchers = new MemoryWatcherList
                    {
                        new MemoryWatcher<ushort>(matchedBase + (int)lap1Offset) { Name = "lap1" },
                        new MemoryWatcher<ushort>(matchedBase + (int)lap2Offset) { Name = "lap2" },
                        new MemoryWatcher<ushort>(matchedBase + (int)lap3Offset) { Name = "lap3" },
                        new MemoryWatcher<byte>(matchedBase + (int)lapCounterOffset) { Name = "lapCounter" },
                        new MemoryWatcher<int>(matchedBase + (int)raceFlowStateOffset) { Name = "raceFlowState" },
                        new MemoryWatcher<byte>(matchedBase + (int)playerReadyOffset) { Name = "playerReady" },
                        new MemoryWatcher<byte>(matchedBase + (int)menuProgressionOffset) { Name = "menuProgression" },
                        new MemoryWatcher<byte>(matchedBase + (int)transitionStateOffset) { Name = "transitionState" },
                        new MemoryWatcher<byte>(matchedBase + (int)pauseSelectionOffset) { Name = "pauseSelection" },
                        new MemoryWatcher<byte>(matchedBase + (int)inDemoOffset) { Name = "inDemo" },
                        new MemoryWatcher<byte>(matchedBase + (int)activeRacersOffset) { Name = "activeRacers" }
                    };

                    if (startCountdownOffset != 0)
                    {
                        vars.watchers.Add(new MemoryWatcher<uint>(
                            matchedBase + (int)startCountdownOffset)
                            { Name = "startCountdown" });
                        vars.hasStartCountdown = true;
                    }
                    else
                    {
                        vars.hasStartCountdown = false;
                    }

                    vars.ramBase = matchedBase;
                    vars.expectedGameId = matchedGameId;
                    vars.swapLapEndian = true;
                    vars.found = true;
                    vars.raceTimingState = 0;
                    return false;
                }
                catch
                {
                    vars.found = false;
                    vars.watchers = null;
                    return false;
                }
            }
            else if (vars.platform == "PCSX2")
            {
                if ((DateTime.Now - vars.lastScanTime).TotalMilliseconds < 4000)
                    return false;
                vars.lastScanTime = DateTime.Now;

                try
                {
                    IntPtr eeBase = vars.ResolvePCSX2EEMemBase(game);
                    string productCode = null;

                    // Resolve EEmem export (PCSX2 1.7 / 2.0+ / Nightly)
                    if (eeBase != IntPtr.Zero)
                    {
                        try
                        {
                            byte[] signatureBytes = game.ReadBytes((IntPtr)(eeBase.ToInt64() + 0x1F5F32), 10);
                            if (signatureBytes != null && signatureBytes.Length >= 10)
                                productCode = System.Text.Encoding.ASCII.GetString(signatureBytes);
                        }
                        catch
                        {
                            productCode = null;
                        }

                        if (!vars.IsSonicGemsPS2ProductCode(productCode))
                            return false;

                        vars.ramBase = eeBase;
                    }
                    else
                    {
                        // Fallback for legacy 32-bit PCSX2 (0x20000000)
                        try
                        {
                            byte[] signatureBytes = game.ReadBytes((IntPtr)0x201F5F32, 10);
                            if (signatureBytes != null && signatureBytes.Length >= 10)
                                productCode = System.Text.Encoding.ASCII.GetString(signatureBytes);
                        }
                        catch
                        {
                            productCode = null;
                        }

                        if (!vars.IsSonicGemsPS2ProductCode(productCode))
                            return false;

                        vars.ramBase = (IntPtr)0x20000000;
                    }

                    if (vars.ramBase == IntPtr.Zero)
                        return false;

                    long baseAddress = vars.ramBase.ToInt64();

                    vars.watchers = new MemoryWatcherList
                    {
                        new MemoryWatcher<ushort>((IntPtr)(baseAddress + 0x4F0008L)) { Name = "lap1" },
                        new MemoryWatcher<ushort>((IntPtr)(baseAddress + 0x4F000CL)) { Name = "lap2" },
                        new MemoryWatcher<ushort>((IntPtr)(baseAddress + 0x4F0010L)) { Name = "lap3" },
                        new MemoryWatcher<byte>((IntPtr)(baseAddress + 0x4F0016L)) { Name = "lapCounter" },
                        new MemoryWatcher<uint>((IntPtr)(baseAddress + 0x4F479CL)) { Name = "startCountdown" },
                        new MemoryWatcher<int>((IntPtr)(baseAddress + 0x4F4750L)) { Name = "raceFlowState" },
                        new MemoryWatcher<byte>((IntPtr)(baseAddress + 0x16116B7L)) { Name = "playerReady" },
                        new MemoryWatcher<byte>((IntPtr)(baseAddress + 0x517634L)) { Name = "menuProgression" },
                        new MemoryWatcher<byte>((IntPtr)(baseAddress + 0x4F4710L)) { Name = "transitionState" },
                        new MemoryWatcher<byte>((IntPtr)(baseAddress + 0x4F46D8L)) { Name = "pauseSelection" },
                        new MemoryWatcher<byte>((IntPtr)(baseAddress + 0x4EE444L)) { Name = "inDemo" },
                        new MemoryWatcher<byte>((IntPtr)(baseAddress + 0x2DCD1CL)) { Name = "activeRacers" }
                    };

                    vars.hasStartCountdown = true;
                    vars.detectedPS2Region = vars.GetPS2RegionName(productCode);
                    vars.swapLapEndian = false;
                    vars.found = true;
                    vars.raceTimingState = 0;
                    return false;
                }
                catch
                {
                    vars.found = false;
                    vars.watchers = null;
                    vars.ramBase = IntPtr.Zero;
                    return false;
                }
            }
            else
            {
                return false;
            }
        }

        if (vars.platform == "Dolphin")
        {
            if (vars.ramBase == IntPtr.Zero)
            {
                vars.found = false;
                vars.watchers = null;
                return false;
            }

            byte[] currentIdBytes = game.ReadBytes((IntPtr)vars.ramBase, 6);
            if (currentIdBytes == null || currentIdBytes.Length < 6)
            {
                vars.found = false;
                vars.watchers = null;
                return false;
            }

            string currentGameId = System.Text.Encoding.ASCII.GetString(currentIdBytes)
                .Trim('\0', ' ', '\r', '\n');
            if (currentGameId != vars.expectedGameId)
            {
                vars.found = false;
                vars.watchers = null;
                return false;
            }
        }

        try
        {
            vars.watchers.UpdateAll(game);
        }
        catch
        {
            vars.found = false;
            vars.watchers = null;
            if (vars.platform == "PCSX2")
                vars.ramBase = IntPtr.Zero;
            return false;
        }

        ushort lap1 = vars.watchers["lap1"].Current;
        ushort lap2 = vars.watchers["lap2"].Current;
        ushort lap3 = vars.watchers["lap3"].Current;

        if (vars.swapLapEndian)
        {
            lap1 = vars.SwapEndian16(lap1);
            lap2 = vars.SwapEndian16(lap2);
            lap3 = vars.SwapEndian16(lap3);
        }

        vars.lapTotal = (int)lap1 + (int)lap2 + (int)lap3;

        bool isDemo = vars.watchers["inDemo"].Current == 2;

        // A positive countdown proves that a new race session has been loaded.
        // Use the same event to re-arm the split latch for the next race.
        if (!isDemo && vars.watchers["startCountdown"].Current > 0)
        {
            vars.raceSessionActive = true;
            vars.splitDone = false;
        }

        // Any game-controlled finish or special race exit ends the session.
        // Retire is handled separately below because raceFlowState can remain 0.
        if (vars.raceSessionActive &&
            vars.watchers["raceFlowState"].Current != 0)
        {
            vars.raceSessionActive = false;
        }

        bool activeRaceForReset =
            vars.raceSessionActive &&
            vars.watchers["startCountdown"].Current == 0 &&
            vars.watchers["raceFlowState"].Current == 0;

        if (timer.CurrentPhase == TimerPhase.NotRunning)
        {
            bool normalStart =
                vars.watchers["menuProgression"].Current == 1 &&
                vars.watchers["menuProgression"].Old == 255 &&
                vars.watchers["playerReady"].Current == 1 &&
                vars.watchers["playerReady"].Old == 1 &&
                !isDemo;

            bool retryStart =
                settings["retry_start"] &&
                vars.watchers["pauseSelection"].Current == 1 &&
                vars.watchers["transitionState"].Current == 2 &&
                vars.watchers["transitionState"].Old != 2 &&
                !isDemo;

            if (normalStart || retryStart)
            {
                vars.ResetRunTiming();
                vars.startRequested = true;
            }
            else
            {
                vars.timerCount = 0L;
                vars.storedTime = TimeSpan.Zero;
                vars.displayedGameTime = TimeSpan.Zero;
                vars.stableGameTime = TimeSpan.Zero;
                vars.raceTimingState = 0;
                vars.oldLapTotal = vars.lapTotal;
            }
        }
        else if (timer.CurrentPhase == TimerPhase.Running)
        {
            if (isDemo)
            {
                // Rebase lapTotal so replay timing cannot accumulate after the demo ends.
                vars.oldLapTotal = vars.lapTotal;
            }
            else
            {
                int delta = vars.lapTotal - vars.oldLapTotal;

                if (delta > 0 && delta < 600)
                {
                    vars.raceTimingState = 3;
                    vars.timerCount += delta;
                    vars.PublishGameTime();
                }

                bool raceFinished =
                    !isDemo &&
                    !vars.splitDone &&
                    vars.watchers["lapCounter"].Old != 3 &&
                    vars.watchers["lapCounter"].Current == 3;

                if (raceFinished)
                {
                    // Lock before splitting to prevent duplicate splits during post-race setup.
                    vars.splitDone = true;
                    vars.CommitRaceTime();
                    vars.splitRequested = true;
                }

                bool exitSelected =
                    activeRaceForReset &&
                    !isDemo &&
                    vars.watchers["pauseSelection"].Current == 2 &&
                    vars.watchers["transitionState"].Old != 2 &&
                    vars.watchers["transitionState"].Current == 2;

                bool completedTwoPlayerRace =
                    vars.watchers["lapCounter"].Current == 3 &&
                    vars.watchers["activeRacers"].Current == 2;

                if (exitSelected && !completedTwoPlayerRace)
                {
                    // Consume the active session immediately. pauseSelection can
                    // remain 2 after Retire, so later menu fades must not reset.
                    vars.raceSessionActive = false;
                    vars.resetRequested = true;
                }
            }
        }
        else
        {
            vars.oldLapTotal = vars.lapTotal;
        }

        vars.oldLapTotal = vars.lapTotal;
        return true;
    }
    catch
    {
        return false;
    }
}

start
{
    return vars.startRequested;
}

onStart
{
    // Prevent Game Time display from briefly showing RTA on run start.
    timer.SetGameTime(TimeSpan.Zero);
    timer.IsGameTimePaused = true;

    vars.displayedGameTime = TimeSpan.Zero;
    vars.stableGameTime = TimeSpan.Zero;
    vars.timerCount = 0L;
    vars.splitDone = false;
}

split
{
    // Consume the one-shot request because LiveSplit may evaluate split multiple times per tick.
    bool shouldSplit = vars.splitRequested;
    vars.splitRequested = false;
    return shouldSplit;
}

reset
{
    // Consume the one-shot request so the same Retire transition cannot be
    // returned more than once before update runs again.
    bool shouldReset = vars.resetRequested;
    vars.resetRequested = false;
    return shouldReset;
}

gameTime
{
    return vars.displayedGameTime;
}

isLoading
{
    return true;
}
