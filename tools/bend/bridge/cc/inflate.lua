-- RFC 1951 raw DEFLATE. Keep a 32 KiB sliding window and flush completed
-- chunks as strings so memory use stays small on a ComputerCraft client.
local floor, byte, concat = math.floor, string.byte, table.concat
local chars, powers = {}, {}
for i = 0, 255 do chars[i] = string.char(i) end
for i = 0, 16 do powers[i] = 2 ^ i end

-- Canonical codes in length then symbol order. The initial 1 preserves
-- leading zeroes: the first code of length three is keyed by binary 1000.
local function tree(lengths, first, count)
  local codes, key = {}, 1
  for width = 1, 15 do
    key = key * 2
    for i = first, first + count - 1 do
      if lengths[i] == width then
        assert(key < powers[width + 1], "oversubscribed Huffman tree")
        codes[key] = i - first
        key = key + 1
      end
    end
  end
  return codes
end

local fixed = {}
for i = 0, 287 do
  fixed[i] = i < 144 and 8 or i < 256 and 9 or i < 280 and 7 or 8
end
for i = 288, 319 do fixed[i] = 5 end
local literals, distances = tree(fixed, 0, 288), tree(fixed, 288, 32)
local order = {16,17,18,0,8,7,9,6,10,5,11,4,12,3,13,2,14,1,15}

return function(data, limit)
  limit = limit or 4194304
  -- Avoid a string.byte call against a multi-megabyte Lua string for
  -- every input byte on CC hosts. Refill a small window instead.
  local page, start = "", 1
  local pos, bits, left = 1, 0, 0
  local function read(n)
    while left < n do
      if pos >= start + #page then
        page, start = data:sub(pos, pos + 4095), pos
      end
      local b = assert(byte(page, pos - start + 1), "truncated DEFLATE data")
      bits, pos, left = bits + b * powers[left], pos + 1, left + 8
    end
    local v = bits % powers[n]
    bits, left = floor(bits / powers[n]), left - n
    return v
  end

  local function symbol(codes)
    local key = 1
    for i = 1, 15 do
      key = key * 2 + read(1)
      if codes[key] then return codes[key] end
    end
    error("invalid Huffman code")
  end

  local function dynamic()
    local nl, nd, nc = read(5) + 257, read(5) + 1, read(4) + 4
    assert(nl <= 286, "invalid literal count")
    local lengths = {}
    for i = 1, nc do lengths[order[i]] = read(3) end
    local codes, result = tree(lengths, 0, 19), {}
    while #result < nl + nd do
      local value, times = symbol(codes), 1
      if value == 16 then
        value, times = assert(result[#result], "missing repeat value"), read(2) + 3
      elseif value == 17 then value, times = 0, read(3) + 3
      elseif value == 18 then value, times = 0, read(7) + 11 end
      for i = 1, times do result[#result + 1] = value end
    end
    assert(#result == nl + nd and result[257] > 0, "invalid code lengths")
    return tree(result, 1, nl), tree(result, nl + 1, nd)
  end

  local window, chunks, size, nextByte = {}, {}, 0, 1
  local function emit(c)
    if size >= limit then error("DEFLATE output exceeds " .. floor(limit / 1048576) .. " MiB") end
    window[nextByte] = c
    size, nextByte = size + 1, nextByte + 1
    if nextByte > 32768 then
      chunks[#chunks + 1] = concat(window)
      nextByte = 1
      if #chunks % 2 == 0 and os.queueEvent then
        os.queueEvent("bend_inflate")
        os.pullEvent("bend_inflate")
      end
    end
  end

  -- For each group of four length codes or two distance codes, the
  -- number of extra bits increases by one after the first two groups.
  local function span(code, group)
    if code < group * 2 then return code end
    local extra = floor(code / group) - 1
    return (group + code % group) * powers[extra] + read(extra)
  end

  local final
  repeat
    final = read(1)
    local kind = read(2)
    if kind == 0 then
      bits, left = 0, 0
      local n = read(16)
      assert(n + read(16) == 65535, "invalid stored length")
      for i = 1, n do emit(chars[read(8)]) end
    else
      assert(kind ~= 3, "invalid DEFLATE block")
      local lit, dist = literals, distances
      if kind == 2 then lit, dist = dynamic() end
      while true do
        local s = symbol(lit)
        if s == 256 then break end
        if s < 256 then emit(chars[s])
        else
          assert(s <= 285, "invalid length code")
          local n = s == 285 and 258 or 3 + span(s - 257, 4)
          local d = symbol(dist)
          assert(d <= 29, "invalid distance code")
          local back = 1 + span(d, 2)
          assert(back <= size, "invalid back reference")
          for i = 1, n do emit(window[(nextByte - 1 - back) % 32768 + 1]) end
        end
      end
    end
  until final == 1
  assert(pos == #data + 1, "trailing DEFLATE data")
  chunks[#chunks + 1] = concat(window, "", 1, nextByte - 1)
  return concat(chunks)
end
