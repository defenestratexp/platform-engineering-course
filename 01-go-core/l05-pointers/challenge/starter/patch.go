// Package patch applies partial updates ("patches") to a deployment record, the way a
// PATCH endpoint or a config overlay does: only the fields the caller sent are changed.
package patch

import "errors"

// Deployment is the stored record.
type Deployment struct {
	Image    string
	Replicas int
	Paused   bool
	Labels   map[string]string
}

// Patch is a partial update.
//
// TODO: this version can't tell "the caller didn't send replicas" from "the caller sent
// replicas: 0", so every patch that doesn't mention replicas scales the deployment to zero.
// See the challenge README for the field types the contract requires.
type Patch struct {
	Image    string            `json:"image"`
	Replicas int               `json:"replicas"`
	Paused   bool              `json:"paused"`
	Labels   map[string]string `json:"labels"`
}

// Ptr returns a pointer to a copy of v.
//
// TODO: implement; see the challenge README.

// Decode parses a JSON patch body.
func Decode(data []byte) (Patch, error) {
	return Patch{}, errors.New("not implemented")
}

// Apply returns d with p applied.
func Apply(d Deployment, p Patch) Deployment {
	return d
}

// ApplyAll applies p to every deployment in ds.
func ApplyAll(ds []Deployment, p Patch) {
}

// Scale changes d.Replicas by delta.
func Scale(d *Deployment, delta int) error {
	return errors.New("not implemented")
}
