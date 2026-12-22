class Counter /+
      ^^^^^^^ [warn]: Class `Counter` mixes public fields and methods; make the fields private or turn it into a plain struct. +/
{
	int count;

	void increment() { count++; }
}
