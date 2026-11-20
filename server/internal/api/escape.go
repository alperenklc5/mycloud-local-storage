package api

import "net/url"

// urlEscape encodes a filename for the RFC 5987 filename* parameter.
func urlEscape(name string) string {
	return url.PathEscape(name)
}
