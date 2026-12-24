import Base

# Natural countdown exposes the two independent recursive calls.
def fib(+n: Nat) -> U32:
  match n:
    case 0n:
      0
    case 1n+0n:
      1
    case 2n+p:
      a b = fib(1n+p) fib(p)
      U32.add(a, b)
