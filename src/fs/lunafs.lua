-- Luna OS / ERTH Ind.
-- LunaFS v1 Filesystem Driver (4KB blocks, bitmap allocator, 10 direct + 1024 indirect1 blocks)

local bin = require("src.blk.bin")
local fmt = require("src.fs.lunafs_format")
local errno = require("src.core.errno")
local dmesg = require("src.core.dmesg")

local lunafs = {}

local ZERO_BLOCK = string.rep("\0", fmt.BLOCK_SIZE)

local function read_block(blk, b_idx)
    return blk.read_sectors(b_idx * fmt.SECTORS_PER_BLOCK, fmt.SECTORS_PER_BLOCK)
end

local function write_block(blk, b_idx, data)
    return blk.write_sectors(b_idx * fmt.SECTORS_PER_BLOCK, bin.pad_right(data, fmt.BLOCK_SIZE, "\0"))
end

-- Format a block device (partition or RAID array) with LunaFS v1.
function lunafs.mkfs(blk, opts)
    opts = opts or {}
    if not blk or (blk.sector_count or 0) < 64 then
        return nil, errno.ENOSPC, "device too small for LunaFS"
    end

    local total_blocks = math.floor(blk.sector_count / fmt.SECTORS_PER_BLOCK)
    local inode_count = opts.inode_count or math.min(2048, math.max(64, math.floor(total_blocks / 2)))
    local inode_blocks = math.ceil(inode_count / fmt.INODES_PER_BLOCK)
    local bitmap_blocks = math.ceil(total_blocks / (fmt.BLOCK_SIZE * 8))

    local bitmap_start = 1
    local inode_start = bitmap_start + bitmap_blocks
    local data_start = inode_start + inode_blocks
    if data_start + 2 >= total_blocks then
        return nil, errno.ENOSPC, "insufficient blocks for LunaFS metadata"
    end

    -- Build initial bitmap marking metadata blocks 0..(data_start-1) + root dir block (data_start) as used
    local used_until = data_start -- block index of root dir data
    local bmp_bytes = {}
    for b = 0, bitmap_blocks - 1 do
        local byte_arr = {}
        for byte_i = 0, fmt.BLOCK_SIZE - 1 do
            local val = 0
            local base_blk = b * fmt.BLOCK_SIZE * 8 + byte_i * 8
            for bit = 0, 7 do
                if (base_blk + bit) <= used_until then
                    val = val + (2 ^ bit)
                end
            end
            byte_arr[byte_i + 1] = string.char(val)
        end
        local ok, ec, em = write_block(blk, bitmap_start + b, table.concat(byte_arr))
        if not ok then return nil, ec, em end
    end

    -- Zero inode table blocks
    for i = 0, inode_blocks - 1 do
        local ok, ec, em = write_block(blk, inode_start + i, ZERO_BLOCK)
        if not ok then return nil, ec, em end
    end

    -- Create root directory "/" at inode 1, data block at data_start
    local root_entries = fmt.encode_dir({
        { ino = 1, kind = fmt.TYPE_DIR, name = "." },
        { ino = 1, kind = fmt.TYPE_DIR, name = ".." },
    })
    local ok, ec, em = write_block(blk, data_start, bin.pad_right(root_entries, fmt.BLOCK_SIZE, "\0"))
    if not ok then return nil, ec, em end

    local root_ino = fmt.encode_inode({
        kind = fmt.TYPE_DIR,
        mode = 493, -- 0755
        uid = 0,
        gid = 0,
        size = #root_entries,
        links = 2,
        ctime = 0,
        mtime = 0,
        direct = { data_start },
        indirect1 = 0,
    })
    local ino_blk0 = root_ino .. string.rep("\0", fmt.BLOCK_SIZE - fmt.INODE_SIZE)
    ok, ec, em = write_block(blk, inode_start, ino_blk0)
    if not ok then return nil, ec, em end

    local sb = {
        block_size = fmt.BLOCK_SIZE,
        total_blocks = total_blocks,
        inode_count = inode_count,
        bitmap_start = bitmap_start,
        bitmap_blocks = bitmap_blocks,
        inode_start = inode_start,
        inode_blocks = inode_blocks,
        data_start = data_start,
        free_blocks = total_blocks - (data_start + 1),
        root_ino = 1,
    }
    ok, ec, em = write_block(blk, 0, fmt.encode_superblock(sb))
    if not ok then return nil, ec, em end

    dmesg.info("lunafs", ("Formatted %s (%d blocks = %d KB, %d inodes)"):format(
        blk.name, total_blocks, total_blocks * 4, inode_count
    ))
    return true
end

-- Mount an existing LunaFS block device.
function lunafs.mount(blk, opts)
    opts = opts or {}
    local blk0, ec, em = read_block(blk, 0)
    if not blk0 then return nil, ec, em end

    local sb, serr = fmt.decode_superblock(blk0)
    if not sb then
        return nil, errno.EINVAL, serr
    end

    local fs = {
        kind = "lunafs",
        blk = blk,
        sb = sb,
        readonly = opts.readonly == true,
    }

    local function sync_sb()
        return write_block(blk, 0, fmt.encode_superblock(sb))
    end

    local function read_inode(ino_num)
        if ino_num < 1 or ino_num > sb.inode_count then
            return nil, errno.EINVAL, "inode out of range"
        end
        local idx0 = ino_num - 1
        local b_off = math.floor(idx0 / fmt.INODES_PER_BLOCK)
        local slot = idx0 % fmt.INODES_PER_BLOCK
        local bdata, err_c, err_m = read_block(blk, sb.inode_start + b_off)
        if not bdata then return nil, err_c, err_m end
        local off = slot * fmt.INODE_SIZE + 1
        local ino = fmt.decode_inode(bdata:sub(off, off + fmt.INODE_SIZE - 1))
        if not ino then return nil, errno.ENOENT, "free inode" end
        ino.ino = ino_num
        return ino
    end

    local function write_inode(ino_num, ino_tbl)
        local idx0 = ino_num - 1
        local b_off = math.floor(idx0 / fmt.INODES_PER_BLOCK)
        local slot = idx0 % fmt.INODES_PER_BLOCK
        local bdata, err_c, err_m = read_block(blk, sb.inode_start + b_off)
        if not bdata then return nil, err_c, err_m end
        local off = slot * fmt.INODE_SIZE
        local encoded = ino_tbl and fmt.encode_inode(ino_tbl) or string.rep("\0", fmt.INODE_SIZE)
        local updated = bdata:sub(1, off) .. encoded .. bdata:sub(off + fmt.INODE_SIZE + 1)
        return write_block(blk, sb.inode_start + b_off, updated)
    end

    local function alloc_inode()
        for b = 0, sb.inode_blocks - 1 do
            local bdata, err_c, err_m = read_block(blk, sb.inode_start + b)
            if not bdata then return nil, err_c, err_m end
            for s = 0, fmt.INODES_PER_BLOCK - 1 do
                local ino_num = b * fmt.INODES_PER_BLOCK + s + 1
                if ino_num > sb.inode_count then break end
                local off = s * fmt.INODE_SIZE + 1
                if bin.read_u16le(bdata, off) == fmt.TYPE_FREE then
                    return ino_num
                end
            end
        end
        return nil, errno.ENOSPC, "no free inodes"
    end

    local function alloc_block()
        if sb.free_blocks <= 0 then
            return nil, errno.ENOSPC, "no free blocks"
        end
        for b = 0, sb.bitmap_blocks - 1 do
            local bdata, err_c, err_m = read_block(blk, sb.bitmap_start + b)
            if not bdata then return nil, err_c, err_m end
            for byte_i = 1, fmt.BLOCK_SIZE do
                local byte_val = bdata:byte(byte_i)
                if byte_val < 255 then
                    for bit = 0, 7 do
                        local mask = 2 ^ bit
                        if math.floor(byte_val / mask) % 2 == 0 then
                            local blk_num = b * fmt.BLOCK_SIZE * 8 + (byte_i - 1) * 8 + bit
                            if blk_num < sb.total_blocks then
                                local new_byte = string.char(byte_val + mask)
                                local updated = bdata:sub(1, byte_i - 1) .. new_byte .. bdata:sub(byte_i + 1)
                                local ok, wc, wm = write_block(blk, sb.bitmap_start + b, updated)
                                if not ok then return nil, wc, wm end
                                sb.free_blocks = sb.free_blocks - 1
                                sync_sb()
                                return blk_num
                            end
                        end
                    end
                end
            end
        end
        return nil, errno.ENOSPC, "bitmap exhausted"
    end

    local function free_block(blk_num)
        if not blk_num or blk_num < sb.data_start or blk_num >= sb.total_blocks then
            return true
        end
        local b = math.floor(blk_num / (fmt.BLOCK_SIZE * 8))
        local rem = blk_num % (fmt.BLOCK_SIZE * 8)
        local byte_i = math.floor(rem / 8) + 1
        local bit = rem % 8
        local bdata = read_block(blk, sb.bitmap_start + b)
        if not bdata then return false end
        local byte_val = bdata:byte(byte_i)
        local mask = 2 ^ bit
        if math.floor(byte_val / mask) % 2 == 1 then
            local updated = bdata:sub(1, byte_i - 1) .. string.char(byte_val - mask) .. bdata:sub(byte_i + 1)
            write_block(blk, sb.bitmap_start + b, updated)
            sb.free_blocks = sb.free_blocks + 1
            sync_sb()
        end
        return true
    end

    -- Resolve logical file block index (0-based) to physical block number (or 0 if sparse)
    local function get_file_block(ino, lblock, allocate)
        if lblock < fmt.DIRECT_COUNT then
            local p = ino.direct[lblock + 1] or 0
            if p == 0 and allocate then
                local nb, ec, em = alloc_block()
                if not nb then return nil, ec, em end
                write_block(blk, nb, ZERO_BLOCK)
                ino.direct[lblock + 1] = nb
                p = nb
            end
            return p
        end

        local ind_idx = lblock - fmt.DIRECT_COUNT
        if ind_idx >= fmt.PTRS_PER_BLOCK then
            return nil, errno.E2BIG, "file exceeds max LunaFS indirect1 size (~4.1MB)"
        end

        if (ino.indirect1 or 0) == 0 then
            if not allocate then return 0 end
            local nb, ec, em = alloc_block()
            if not nb then return nil, ec, em end
            write_block(blk, nb, ZERO_BLOCK)
            ino.indirect1 = nb
        end

        local ind_blk, ec, em = read_block(blk, ino.indirect1)
        if not ind_blk then return nil, ec, em end
        local off = ind_idx * 4 + 1
        local p = bin.read_u32le(ind_blk, off)
        if p == 0 and allocate then
            local nb, nec, nem = alloc_block()
            if not nb then return nil, nec, nem end
            write_block(blk, nb, ZERO_BLOCK)
            local updated = ind_blk:sub(1, off - 1) .. bin.u32le(nb) .. ind_blk:sub(off + 4)
            local ok, wec, wem = write_block(blk, ino.indirect1, updated)
            if not ok then return nil, wec, wem end
            p = nb
        end
        return p
    end

    local function free_all_inode_blocks(ino)
        for i = 1, fmt.DIRECT_COUNT do
            if (ino.direct[i] or 0) > 0 then
                free_block(ino.direct[i])
                ino.direct[i] = 0
            end
        end
        if (ino.indirect1 or 0) > 0 then
            local ind_blk = read_block(blk, ino.indirect1)
            if ind_blk then
                for i = 0, fmt.PTRS_PER_BLOCK - 1 do
                    local p = bin.read_u32le(ind_blk, i * 4 + 1)
                    if p > 0 then free_block(p) end
                end
            end
            free_block(ino.indirect1)
            ino.indirect1 = 0
        end
    end

    function fs.stat(ino_num)
        return read_inode(ino_num)
    end

    function fs.read_data(ino_num, offset, length)
        local ino, ec, em = read_inode(ino_num)
        if not ino then return nil, ec, em end
        offset = offset or 0
        if offset >= ino.size then return "" end
        local max_read = ino.size - offset
        length = math.min(length or max_read, max_read)
        if length <= 0 then return "" end

        local out = {}
        local cur = offset
        local rem = length
        while rem > 0 do
            local lb = math.floor(cur / fmt.BLOCK_SIZE)
            local boff = cur % fmt.BLOCK_SIZE
            local take = math.min(rem, fmt.BLOCK_SIZE - boff)
            local pblk, gec, gem = get_file_block(ino, lb, false)
            if not pblk then return nil, gec, gem end
            if pblk == 0 then
                out[#out + 1] = string.rep("\0", take)
            else
                local bdata, rec, rem_m = read_block(blk, pblk)
                if not bdata then return nil, rec, rem_m end
                out[#out + 1] = bdata:sub(boff + 1, boff + take)
            end
            cur = cur + take
            rem = rem - take
        end
        return table.concat(out)
    end

    function fs.write_data(ino_num, offset, data, truncate)
        if fs.readonly then return nil, errno.EROFS, "read-only filesystem" end
        local ino, ec, em = read_inode(ino_num)
        if not ino then return nil, ec, em end
        if truncate then
            free_all_inode_blocks(ino)
            ino.size = 0
        end

        offset = offset or 0
        local len = #data
        local cur = offset
        local doff = 1
        local rem = len

        while rem > 0 do
            local lb = math.floor(cur / fmt.BLOCK_SIZE)
            local boff = cur % fmt.BLOCK_SIZE
            local take = math.min(rem, fmt.BLOCK_SIZE - boff)
            local pblk, gec, gem = get_file_block(ino, lb, true)
            if not pblk then return nil, gec, gem end

            local bdata
            if take == fmt.BLOCK_SIZE then
                bdata = data:sub(doff, doff + take - 1)
            else
                local old, rec, rem_m = read_block(blk, pblk)
                if not old then return nil, rec, rem_m end
                bdata = old:sub(1, boff) .. data:sub(doff, doff + take - 1) .. old:sub(boff + take + 1)
            end
            local ok, wec, wem = write_block(blk, pblk, bdata)
            if not ok then return nil, wec, wem end

            cur = cur + take
            doff = doff + take
            rem = rem - take
        end

        if offset + len > ino.size then
            ino.size = offset + len
        end
        local ok, wc, wm = write_inode(ino_num, ino)
        if not ok then return nil, wc, wm end
        return len
    end

    function fs.listdir(dir_ino)
        local ino, ec, em = read_inode(dir_ino)
        if not ino then return nil, ec, em end
        if ino.kind ~= fmt.TYPE_DIR then return nil, errno.ENOTDIR, "not a directory" end
        local blob, rec, rem = fs.read_data(dir_ino, 0, ino.size)
        if not blob then return nil, rec, rem end
        return fmt.decode_dir(blob)
    end

    function fs.lookup(dir_ino, name)
        local entries, ec, em = fs.listdir(dir_ino)
        if not entries then return nil, ec, em end
        for _, e in ipairs(entries) do
            if e.name == name then
                return e.ino, e.kind
            end
        end
        return nil, errno.ENOENT, "not found"
    end

    local function create_entry(parent_ino, name, kind, mode, uid, gid, init_data)
        if fs.readonly then return nil, errno.EROFS, "read-only filesystem" end
        if type(name) ~= "string" or name == "" or name:find("/", 1, true) then
            return nil, errno.EINVAL, "invalid entry name"
        end
        local entries, ec, em = fs.listdir(parent_ino)
        if not entries then return nil, ec, em end
        for _, e in ipairs(entries) do
            if e.name == name then return nil, errno.EEXIST, "entry exists" end
        end

        local new_ino_num, aec, aem = alloc_inode()
        if not new_ino_num then return nil, aec, aem end

        local new_ino = {
            kind = kind,
            mode = mode,
            uid = uid or 0,
            gid = gid or 0,
            size = 0,
            links = kind == fmt.TYPE_DIR and 2 or 1,
            ctime = 0,
            mtime = 0,
            direct = {},
            indirect1 = 0,
        }
        local ok, wec, wem = write_inode(new_ino_num, new_ino)
        if not ok then return nil, wec, wem end

        if kind == fmt.TYPE_DIR then
            local dir_blob = fmt.encode_dir({
                { ino = new_ino_num, kind = fmt.TYPE_DIR, name = "." },
                { ino = parent_ino, kind = fmt.TYPE_DIR, name = ".." },
            })
            local wok, wd_ec, wd_em = fs.write_data(new_ino_num, 0, dir_blob, true)
            if not wok then return nil, wd_ec, wd_em end
        elseif init_data and #init_data > 0 then
            local wok, wd_ec, wd_em = fs.write_data(new_ino_num, 0, init_data, true)
            if not wok then return nil, wd_ec, wd_em end
        end

        entries[#entries + 1] = { ino = new_ino_num, kind = kind, name = name }
        local pw_ok, p_ec, p_em = fs.write_data(parent_ino, 0, fmt.encode_dir(entries), true)
        if not pw_ok then return nil, p_ec, p_em end

        return new_ino_num
    end

    function fs.mkdir(parent_ino, name, mode, uid, gid)
        return create_entry(parent_ino, name, fmt.TYPE_DIR, mode or 493, uid, gid) -- 0755
    end

    function fs.create_file(parent_ino, name, mode, uid, gid)
        return create_entry(parent_ino, name, fmt.TYPE_FILE, mode or 420, uid, gid) -- 0644
    end

    function fs.create_symlink(parent_ino, name, target, uid, gid)
        return create_entry(parent_ino, name, fmt.TYPE_LINK, 511, uid, gid, tostring(target)) -- 0777
    end

    function fs.unlink(parent_ino, name, is_dir)
        if fs.readonly then return nil, errno.EROFS, "read-only filesystem" end
        if name == "." or name == ".." then return nil, errno.EINVAL, "cannot unlink . or .." end
        local entries, ec, em = fs.listdir(parent_ino)
        if not entries then return nil, ec, em end

        local target_idx, target_entry
        for i, e in ipairs(entries) do
            if e.name == name then
                target_idx, target_entry = i, e
                break
            end
        end
        if not target_entry then return nil, errno.ENOENT, "not found" end

        local ino = read_inode(target_entry.ino)
        if not ino then return nil, errno.ENOENT, "missing inode" end
        if ino.kind == fmt.TYPE_DIR then
            if not is_dir then return nil, errno.EISDIR, "is a directory" end
            local sub = fs.listdir(target_entry.ino)
            if sub and #sub > 2 then
                return nil, errno.ENOTEMPTY, "directory not empty"
            end
        elseif is_dir then
            return nil, errno.ENOTDIR, "not a directory"
        end

        free_all_inode_blocks(ino)
        write_inode(target_entry.ino, nil)
        table.remove(entries, target_idx)
        local ok, wec, wem = fs.write_data(parent_ino, 0, fmt.encode_dir(entries), true)
        if not ok then return nil, wec, wem end
        return true
    end

    function fs.chmod(ino_num, mode)
        if fs.readonly then return nil, errno.EROFS, "read-only filesystem" end
        local ino, ec, em = read_inode(ino_num)
        if not ino then return nil, ec, em end
        ino.mode = mode
        return write_inode(ino_num, ino)
    end

    function fs.chown(ino_num, uid, gid)
        if fs.readonly then return nil, errno.EROFS, "read-only filesystem" end
        local ino, ec, em = read_inode(ino_num)
        if not ino then return nil, ec, em end
        if uid then ino.uid = uid end
        if gid then ino.gid = gid end
        return write_inode(ino_num, ino)
    end

    return fs
end

return lunafs
