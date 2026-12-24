import Base

# Expand one task into two children until depth zero.
def kernel(+n: Nat) -> U32:
  match n:
    case 0n:
      3
    case 1n+p:
      a b = kernel(p) kernel(p)
      U32.add(a, b)
