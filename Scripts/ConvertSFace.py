"""Reproduce the bundled Core ML weights with Python 3.11, coremltools 8.3,
onnx 1.17, numpy 1.26, protobuf 4.25. Input is OpenCV Zoo's SFace 2021dec.
Only needed when regenerating the model, never during an app build or use.
"""
import hashlib
import sys
from pathlib import Path

import coremltools as ct
import onnx
from coremltools.models import datatypes
from coremltools.models.neural_network import NeuralNetworkBuilder
from coremltools.models.neural_network.quantization_utils import _quantize_spec_weights

src = Path(sys.argv[1])
if hashlib.sha256(src.read_bytes()).hexdigest() != "0ba9fbfa01b5270c96627c4ef784da859931e02f04419c829e83484087c34e79":
    raise ValueError("Expected the unquantized OpenCV Zoo SFace 2021dec model")
graph = onnx.load(str(src)).graph
weights = {t.name: onnx.numpy_helper.to_array(t) for t in graph.initializer}
builder = NeuralNetworkBuilder([("rgb", datatypes.Array(3, 112, 112))],
                               [("embedding", datatypes.Array(128))])
for f in (builder.spec.description.input[0], builder.spec.description.output[0]):
    f.type.multiArrayType.dataType = ct.proto.FeatureTypes_pb2.ArrayFeatureType.FLOAT32

previous = "rgb"
for i, node in enumerate(graph.node):
    op = node.op_type
    attrs = {a.name: onnx.helper.get_attribute_value(a) for a in node.attribute}
    params = [weights[key] for key in node.input[1:]]
    out = "embedding" if i == len(graph.node) - 1 else "x" + str(i)
    kw = dict(name=op + str(i), input_name=previous, output_name=out)
    if op == "Sub" or op == "Dropout":
        continue
    if op == "Mul":
        scale = params[0]
        builder.add_scale(W=scale, b=-weights["scalar_op1"] * scale, has_bias=True, **kw)
    elif op == "Conv":
        w = params[0]
        cout, cin, h, width = w.shape
        top, left, bottom, right = attrs["pads"]
        sy, sx = attrs["strides"]
        builder.add_convolution(kernel_channels=cin, output_channels=cout, height=h, width=width,
                                stride_height=sy, stride_width=sx, border_mode="valid", groups=attrs["group"],
                                W=w.transpose(2, 3, 1, 0), b=None, has_bias=False,
                                padding_top=top, padding_bottom=bottom, padding_left=left, padding_right=right, **kw)
    elif op == "BatchNormalization":
        gamma, beta, mean, var = params
        builder.add_batchnorm(channels=gamma.size, gamma=gamma, beta=beta, mean=mean,
                              variance=var, epsilon=attrs["epsilon"], **kw)
    elif op == "PRelu":
        builder.add_activation(non_linearity="PRELU", params=params[0].flatten(), **kw)
    elif op == "Flatten":
        builder.add_flatten(mode=0, **kw)
    elif op == "Gemm":
        w, bias = params
        builder.add_inner_product(W=w, b=bias, input_channels=w.shape[1],
                                  output_channels=w.shape[0], has_bias=True, **kw)
    else:
        raise ValueError(op)
    previous = out
spec = _quantize_spec_weights(builder.spec, nbits=16, quantization_mode=ct.models._QUANTIZATION_MODE_LINEAR_QUANTIZATION)
spec.description.metadata.shortDescription = "SFace 2021dec · MobileFaceNet. Aligned 112x112 RGB in [0,255] to a 128-D embedding."
spec.description.metadata.author = "Yaoyao Zhong, Chengrui Wang, OpenCV Zoo. Converted to FP16 Core ML for MyAlbums."
spec.description.metadata.license = "Apache-2.0"
ct.utils.save_spec(spec, sys.argv[2])
