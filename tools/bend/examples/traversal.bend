import Base

def bump(xs: List<U32>) -> List<U32>:
  match xs:
    case Nil{}:
      Nil{}
    case x <> rest:
      U32.inc(x) <> bump(rest)

def total(xs: List<U32>, acc: U32) -> U32:
  match xs:
    case Nil{}:
      acc
    case x <> rest:
      total(rest, U32.add(acc, U32.mul(x, 3)))

def kernel(xs: List<U32>) -> U32:
  total(bump(xs), 0)
