class Counter /+
      ^^^^^^^ [warn]: This class has a zero-argument constructor as well as a constructor with default arguments. This can be confusing. +/
{
	int count;

	this() {}
	this(int count = 0) { this.count = count; }
}
