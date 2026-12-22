class Buffer {}

void release()
{
	auto buffer = new Buffer;
	delete buffer; /+
	^^^^^^ [warn]: Avoid using the 'delete' keyword. +/
}
