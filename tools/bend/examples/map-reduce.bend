import Base

def mix(x: U32) -> U32:
  U32.xor(x, 42)

def kernel(xs: Array<U32>) -> U32:
  ys = Array.map(~U32, ~U32, ~mix, xs)
  zs = Array.map(~U32, ~U32, ~(x => U32.mul(x, 3)), ys)
  List.foldl(~&1, ~U32, ~U32, ~U32.add, Array.to_list(~U32, zs), 0)
