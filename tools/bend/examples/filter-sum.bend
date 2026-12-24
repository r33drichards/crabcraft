import Base

def keep(x: U32) -> Bool:
  U32.is_ne(U32.and(x, 1), 0)

def kernel(xs: List<&2, U32>) -> U32:
  ys = List.filter(~U32, ~keep, xs)
  List.foldl(~&2, ~U32, ~U32, ~U32.add, ys, 0)
