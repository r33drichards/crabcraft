import Base

def keep(x: U32) -> Bool:
  Bool.not(U32.is_even(x))

def kernel(xs: List<&2, U32>) -> List<&2, U32>:
  List.filter(~U32, ~keep, xs)
