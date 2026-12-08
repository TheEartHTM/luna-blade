-- Luna OS / ERTH Ind.
-- LunaFS v1 On-Disk Binary Format (4096-byte logical blocks over 512-byte sectors)

local bin = require("src.blk.bin")

local fmt = {}

fmt.MAGIC = "LUNAFS01"
fmt.VERSION = 1
fmt.BLOCK_SIZE = 4096
fmt.SECTORS_PER_BLOCK = 8 -- 8 * 512 = 4096
fmt.INODE_SIZE = 128
fmt.INODES_PER_BLOCK = fmt.BLOCK_SIZE / fmt.INODE_SIZE -- 32
fmt.DIRECT_COUNT = 10
fmt.PTRS_PER_BLOCK = fmt.BLOCK_SIZE / 4 -- 1024 uint32 pointers -> up to 4MB+ per file via indirect1

-- Inode types
fmt.TYPE_FREE = 0
fmt.TYPE_FILE = 1
fmt.TYPE_DIR  = 2
fmt.TYPE_LINK = 3

-- Superblock layout (Block 0, 4096 bytes; CRC32 over bytes 1..56):
--  1..8   : Magic "LUNAFS01"
--  9..12  : Version u32le
--  13..16 : Block size u32le (4096)
--  17..20 : Total blocks u32le
--  21..24 : Inode count u32le
--  25..28 : Bitmap start block u32le
--  29..32 : Bitmap block count u32le
--  33..36 : Inode table start block u32le
--  37..40 : Inode table block count u32le
--  41..44 : Data start block u32le
--  45..48 : Free blocks u32le
--  49..52 : Root inode u32le (1)
--  53..56 : Reserved u32le
--  57..60 : CRC32 u32le
function fmt.encode_superblock(sb)
    local head = fmt.MAGIC
        .. bin.u32le(fmt.VERSION)
        .. bin.u32le(sb.block_size)
        .. bin.u32le(sb.total_blocks)
        .. bin.u32le(sb.inode_count)
        .. bin.u32le(sb.bitmap_start)
        .. bin.u32le(sb.bitmap_blocks)
        .. bin.u32le(sb.inode_start)
        .. bin.u32le(sb.inode_blocks)
        .. bin.u32le(sb.data_start)
        .. bin.u32le(sb.free_blocks)
        .. bin.u32le(sb.root_ino or 1)
        .. bin.u32le(0)
    local crc = bin.crc32(head)
    return bin.pad_right(head .. bin.u32le(crc), fmt.BLOCK_SIZE, "\0")
end

function fmt.decode_superblock(blk0)
    if type(blk0) ~= "string" or #blk0 < fmt.BLOCK_SIZE then
        return nil, "invalid superblock size"
    end
    if blk0:sub(1, 8) ~= fmt.MAGIC then
        return nil, "bad LunaFS magic"
    end
    local ver = bin.read_u32le(blk0, 9)
    if ver ~= fmt.VERSION then
        return nil, "unsupported LunaFS version"
    end
    local expected_crc = bin.read_u32le(blk0, 57)
    if expected_crc ~= bin.crc32(blk0:sub(1, 56)) then
        return nil, "superblock CRC32 mismatch"
    end
    return {
        version = ver,
        block_size = bin.read_u32le(blk0, 13),
        total_blocks = bin.read_u32le(blk0, 17),
        inode_count = bin.read_u32le(blk0, 21),
        bitmap_start = bin.read_u32le(blk0, 25),
        bitmap_blocks = bin.read_u32le(blk0, 29),
        inode_start = bin.read_u32le(blk0, 33),
        inode_blocks = bin.read_u32le(blk0, 37),
        data_start = bin.read_u32le(blk0, 41),
        free_blocks = bin.read_u32le(blk0, 45),
        root_ino = bin.read_u32le(blk0, 49),
    }
end

-- Inode layout (128 bytes):
--  1..2   : kind u16le (0=free, 1=file, 2=dir, 3=symlink)
--  3..4   : mode u16le (UNIX rwxrwxrwx bits)
--  5..8   : uid u32le
--  9..12  : gid u32le
--  13..20 : size u64le
--  21..24 : links u32le
--  25..32 : ctime u64le
--  33..40 : mtime u64le
--  41..80 : direct[1..10] (10 * u32le = 40B)
--  81..84 : indirect1 u32le
--  85..128: reserved (44B)
function fmt.encode_inode(ino)
    local ptrs = {}
    for i = 1, fmt.DIRECT_COUNT do
        ptrs[i] = bin.u32le((ino.direct and ino.direct[i]) or 0)
    end
    local raw = bin.u16le(ino.kind or 0)
        .. bin.u16le(ino.mode or 0)
        .. bin.u32le(ino.uid or 0)
        .. bin.u32le(ino.gid or 0)
        .. bin.u64le(ino.size or 0)
        .. bin.u32le(ino.links or 0)
        .. bin.u64le(ino.ctime or 0)
        .. bin.u64le(ino.mtime or 0)
        .. table.concat(ptrs)
        .. bin.u32le(ino.indirect1 or 0)
    return bin.pad_right(raw, fmt.INODE_SIZE, "\0")
end

function fmt.decode_inode(raw128)
    local kind = bin.read_u16le(raw128, 1)
    if kind == fmt.TYPE_FREE then
        return nil
    end
    local direct = {}
    for i = 1, fmt.DIRECT_COUNT do
        direct[i] = bin.read_u32le(raw128, 41 + (i - 1) * 4)
    end
    return {
        kind = kind,
        mode = bin.read_u16le(raw128, 3),
        uid = bin.read_u32le(raw128, 5),
        gid = bin.read_u32le(raw128, 9),
        size = bin.read_u64le(raw128, 13),
        links = bin.read_u32le(raw128, 21),
        ctime = bin.read_u64le(raw128, 25),
        mtime = bin.read_u64le(raw128, 33),
        direct = direct,
        indirect1 = bin.read_u32le(raw128, 81),
    }
end

-- Directory entries serialization:
-- Each entry: [ino u32le][kind u8][name_len u8][name bytes]
function fmt.encode_dir(entries)
    local out = {}
    for _, e in ipairs(entries) do
        local name = tostring(e.name):sub(1, 255)
        out[#out + 1] = bin.u32le(e.ino) .. string.char(e.kind or 1, #name) .. name
    end
    return table.concat(out)
end

function fmt.decode_dir(blob)
    local entries = {}
    local pos = 1
    local len = #blob
    while pos + 5 <= len do
        local ino = bin.read_u32le(blob, pos)
        local kind, nlen = blob:byte(pos + 4, pos + 5)
        if ino == 0 or nlen == 0 or (pos + 5 + nlen) > len then
            break
        end
        local name = blob:sub(pos + 6, pos + 5 + nlen)
        entries[#entries + 1] = { ino = ino, kind = kind, name = name }
        pos = pos + 6 + nlen
    end
    return entries
end

return fmt
