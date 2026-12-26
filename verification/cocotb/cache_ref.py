"""Reference model of a direct-mapped cache: which accesses hit, which evict a
dirty line. It tracks tags only, because the data is checked elsewhere."""


class CacheRef:
    def __init__(self, size: int, line: int, write_back: bool = False):
        self.line = line
        self.lines = size // line
        self.write_back = write_back
        self.held = {}          # index -> line number in memory
        self.dirty = set()      # indexes

    def access(self, addr: int, write: bool = False) -> tuple[bool, bool]:
        """Returns (hit, wrote back a dirty line)."""
        number = addr // self.line
        index = number % self.lines
        hit = self.held.get(index) == number
        evicted = False
        if not hit and (self.write_back or not write):
            evicted = index in self.dirty
            self.dirty.discard(index)
            self.held[index] = number
        if write and self.write_back:
            self.dirty.add(index)
        return hit, evicted
