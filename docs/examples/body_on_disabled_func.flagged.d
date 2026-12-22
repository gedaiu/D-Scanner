struct Session
{
	@disable this() {} /+
	                ^^ [warn]: Constructor marked with '@disabled' should not have a body +/
}
