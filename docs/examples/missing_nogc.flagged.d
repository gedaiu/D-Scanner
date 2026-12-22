int twice(int value) { return value * 2; } /+
    ^^^^^ [warn]: Function `twice` is not `@nogc`; mark it so the compiler rejects hidden allocations. +/
