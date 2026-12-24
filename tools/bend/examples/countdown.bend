import Base

def spin(n: Nat, +x: U32) -> U32:
  match n:
    case 0n:
      x
    case 1n+p:
      +a = U32.xor(x, U32.shln(x, 13n))
      +b = U32.xor(a, U32.shrn(a, 17n))
      spin(p, U32.xor(b, U32.shln(b, 5n)))

def kernel(+x: U32) -> U32:
  spin(U32.to_nat(U32.and(x, 15)), x)
