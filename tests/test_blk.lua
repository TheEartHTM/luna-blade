-- Block Layer, RAID (0/1/JBOD), and GPT Test Suite
-- Run with: luajit tests/test_blk.lua

package.path = "./?.lua;./?/init.lua;" .. package.path

local bin = require("src.blk.bin")
local mem_block = require("src.blk.mem_block")
local raid = require("src.blk.raid")
local gpt = require("src.blk.gpt")
local safe_hal = require("src.hal.safe_hal")
local errno = require("src.core.errno")
local dmesg = require("src.core.dmesg")

local passed = 0
local failed = 0

local function assert_eq(actual, expected, msg)
    if actual ~= expected then
        error(("Assertion failed: %s (expected=%s, actual=%s)"):format(
            msg or "", tostring(expected), tostring(actual)
        ), 2)
    end
end

local function assert_true(cond, msg)
    if not cond then
        error("Assertion failed (expected true): " .. tostring(msg), 2)
    end
end

local function test(name, fn)
    dmesg.clear()
    local ok, err = pcall(fn)
    if ok then
        passed = passed + 1
        print("[PASS] " .. name)
    else
        failed = failed + 1
        print("[FAIL] " .. name .. "\n  " .. tostring(err))
    end
end

-- 1. Binary helpers & CRC32
test("Binary helpers & standard IEEE CRC32", function()
    assert_eq(bin.crc32("123456789"), 0xCBF43926, "CRC32('123456789') matches IEEE 802.3")
    assert_eq(bin.read_u16le(bin.u16le(0xBEEF), 1), 0xBEEF, "u16le roundtrip")
    assert_eq(bin.read_u32le(bin.u32le(0xDEADBEEF), 1), 0xDEADBEEF, "u32le roundtrip")
    assert_eq(bin.read_u64le(bin.u64le(1234567890123), 1), 1234567890123, "u64le roundtrip")

    local g_str = "0FC63DAF-8483-4772-8E79-3D69D8477DE4"
    local g_raw = bin.guid_from_str(g_str)
    assert_eq(#g_raw, 16, "GUID raw length is 16")
    assert_eq(bin.guid_to_str(g_raw), g_str, "GUID roundtrip")
end)

-- 2. mem_block over Safe HAL across 16KB bank boundaries
test("mem_block reads/writes across 16KB bank boundaries via Safe HAL", function()
    local files = {}
    local fake_env = {
        fs = {
            exists = function(p) return files[p] ~= nil end,
            makeDir = function() end,
            open = function(p, mode)
                if mode == "wb" then
                    return {
                        write = function(s) files[p] = s end,
                        close = function() end,
                    }
                end
                if not files[p] then return nil, "No such file" end
                return {
                    readAll = function() return files[p] end,
                    close = function() end,
                }
            end,
        },
    }
    local hal = safe_hal.init(fake_env, { wrap_handles = true })
    local dev = assert(mem_block.open_mem(hal, { id = 67, path = "mem", capacity = 1000000 }, "mem0"))
    assert_eq(dev.sector_count, 1920, "1920 sectors on 1MB module")

    -- Write 6 sectors starting at LBA 30 (crosses bank 0 -> bank 1 boundary at LBA 32)
    local payload = string.rep("A", 512) .. string.rep("B", 512)
        .. string.rep("C", 512) .. string.rep("D", 512)
        .. string.rep("E", 512) .. string.rep("F", 512)
    assert_true(dev.write_sectors(30, payload))

    local got = assert(dev.read_sectors(30, 6))
    assert_eq(got, payload, "cross-bank read matches written data")

    -- Unwritten sector returns zeroes
    local z = assert(dev.read_sectors(100, 1))
    assert_eq(z, string.rep("\0", 512), "sparse unwritten sector returns zeroes")

    -- Out of range returns EINVAL
    local bad, err_c = dev.read_sectors(1920, 1)
    assert_eq(bad, nil)
    assert_eq(err_c, errno.EINVAL)
end)

-- 3. RAID-0 across 4x 1MB mem modules storing > 1MB contiguous payload
test("RAID-0 across 4x 1MB modules stores and reads 1.5MB (>1MB) payload", function()
    local devs = {}
    for i = 0, 3 do
        devs[#devs + 1] = mem_block.new_ram_disk("mem" .. i, 1920)
    end

    local md0 = assert(raid.create(devs, { level = "raid0", chunk_sectors = 8, name = "md0" }))
    -- Each disk has 1919 usable sectors; floor(1919/8)*8 = 1912 -> 1912 * 4 = 7648 sectors (~3.82 MB)
    assert_eq(md0.sector_count, 7648, "RAID-0 total sectors")

    -- Build 1.5 MB (3072 sectors) patterned payload
    local chunks = {}
    for s = 0, 3071 do
        local tag = ("S%04d:"):format(s)
        chunks[s + 1] = tag .. string.rep(string.char(65 + (s % 26)), 512 - #tag)
    end
    local big_blob = table.concat(chunks)
    assert_eq(#big_blob, 1572864, "1.5 MB payload size")

    assert_true(md0.write_sectors(100, big_blob))

    -- Re-scan disks from scratch via LUNARAID superblocks
    local scanned = raid.scan(devs)
    assert_eq(#scanned, 1, "raid.scan assembled 1 array")
    local md0_re = scanned[1]
    assert_eq(md0_re.sector_count, 7648)

    local read_back = assert(md0_re.read_sectors(100, 3072))
    assert_eq(read_back, big_blob, "1.5 MB payload read back identically after raid.scan")
end)

-- 4. RAID-1 mirror survives loss of 1 disk
test("RAID-1 mirror survives single disk failure", function()
    local d0 = mem_block.new_ram_disk("mem0", 1920)
    local d1 = mem_block.new_ram_disk("mem1", 1920)
    local md = assert(raid.create({ d0, d1 }, { level = "raid1", name = "md0" }))

    local data = "MIRROR_DATA_" .. string.rep("Z", 500)
    assert_true(md.write_sectors(10, data))

    -- Only d1 survives
    local scanned = raid.scan({ d1 })
    assert_eq(#scanned, 1, "degraded RAID-1 still assembles")
    local got = assert(scanned[1].read_sectors(10, 1))
    assert_eq(got, data, "mirror data intact on surviving disk")
end)

-- 5. GPT on top of RAID-0 + backup GPT recovery + >1MB write inside partition
test("GPT over RAID-0 formats, recovers from backup header, and stores >1MB in partition", function()
    local devs = {}
    for i = 0, 3 do
        devs[#devs + 1] = mem_block.new_ram_disk("mem" .. i, 1920)
    end
    local md0 = assert(raid.create(devs, { level = "raid0", chunk_sectors = 8, name = "md0" }))
    assert_true(gpt.format(md0))

    local p1 = assert(gpt.add_partition(md0, {
        type_guid = gpt.TYPE_BIOS_BOOT,
        size_sectors = 128, -- 64 KB
        name = "BIOS Boot",
    }))
    assert_eq(p1.first_lba, 34, "p1 starts at first usable LBA 34")
    assert_eq(p1.last_lba, 161, "p1 ends at 161")

    local p2 = assert(gpt.add_partition(md0, {
        type_guid = gpt.TYPE_LINUX_FS,
        name = "Luna Root",
    }))
    assert_eq(p2.first_lba, 162, "p2 starts immediately after p1")
    assert_true((p2.last_lba - p2.first_lba + 1) > 7000, "p2 has >3.5 MB space")

    local parsed = assert(gpt.read(md0))
    assert_eq(parsed.source, "primary", "reads primary GPT normally")
    assert_eq(#parsed.partitions, 2, "2 partitions present")
    assert_eq(parsed.partitions[1].name, "BIOS Boot")
    assert_eq(parsed.partitions[2].name, "Luna Root")

    -- Corrupt primary GPT header (LBA 1) and verify automatic backup recovery
    assert_true(md0.write_sectors(1, string.rep("X", 512)))
    local recovered = assert(gpt.read(md0))
    assert_eq(recovered.source, "backup", "recovered from backup GPT header")
    assert_eq(#recovered.partitions, 2, "backup GPT preserved both partitions")

    -- Open partition p2 and write 1.2 MB (2400 sectors)
    local md0p2 = assert(gpt.open_partition(md0, recovered.partitions[2]))
    local blob_1_2mb = string.rep("LUNA_OS_", 153600) -- 1,228,800 bytes = 2400 * 512
    assert_true(md0p2.write_sectors(0, blob_1_2mb))
    local got = assert(md0p2.read_sectors(0, 2400))
    assert_eq(got, blob_1_2mb, "1.2 MB partition payload verified")

    -- Partition boundary protection
    local oob, oob_err = md0p2.read_sectors(md0p2.sector_count, 1)
    assert_eq(oob, nil)
    assert_eq(oob_err, errno.EINVAL)
end)

print(("\nBlock Layer Results: %d passed, %d failed"):format(passed, failed))
if failed > 0 then
    os.exit(1)
end
