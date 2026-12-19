package launcher

import (
	"errors"
	"net/url"
	"strings"
)

// unescapePath decodes the path of a file:// URI.
func unescapePath(p string) (string, error) {
	s, err := url.PathUnescape(p)
	if err == nil && (!strings.HasPrefix(s, "/") || strings.ContainsRune(s, 0)) {
		err = errors.New("not a local file")
	}
	return s, err
}
