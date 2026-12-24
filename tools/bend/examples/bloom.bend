import Base

# Two probes. The low five bits select a bit and the upper bits select a word.
def first_probe(+x: U32) -> U32:
  a = U32.xor(x, U32.shrn(x, 16n))
  +b = U32.mul(a, 2146121005)
  U32.xor(b, U32.shrn(b, 15n))

def second_probe(x: U32) -> U32:
  +a = U32.xor(x, 2654435769)
  b = U32.xor(a, U32.shrn(a, 14n))
  +c = U32.mul(b, 2221713035)
  U32.xor(c, U32.shrn(c, 16n))

def index(h: U32, width: U32) -> U32:
  U32.mod(U32.shrn(h, 5n), width)

def mask(h: U32) -> U32:
  U32.shln(1, U32.to_nat(U32.and(h, 31)))

def merge(a: U32, b: U32) -> U32:
  U32.or(a, b)

def hit(word: U32, h: U32) -> U32:
  U32.and(1, U32.shrn(word, U32.to_nat(U32.and(h, 31))))

def contains(a: U32, h: U32, b: U32, k: U32) -> U32:
  U32.and(hit(a, h), hit(b, k))
