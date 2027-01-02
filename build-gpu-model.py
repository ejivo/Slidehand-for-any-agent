"""Build the Slidehand DirectML recognition graph from RapidOCR 3.10.1."""
from pathlib import Path
import hashlib
import sys

target = Path(__file__).resolve().parent / "native/target"
sys.path.insert(0, str(target / "gpu-tools"))
import onnx
from onnx import helper, TensorProto

dest = target / "gpu-graph"
name = "PP-OCRv6_rec_small.onnx"
data = Path(sys.argv[1]).read_bytes()
if hashlib.sha256(data).hexdigest() != "6f327246b50388f3c176ae304bd95767ea6dc0c9ae92153ef8cbe210b3c14884":
    raise ValueError("Expected the 0.4.0 recognizer")
model = onnx.load_from_string(data)
model.doc_string += "\nModified by Slidehand: emit top character index and score per timestep."
graph = model.graph
out = graph.output[0]
graph.node.extend([
    helper.make_node("ArgMax", [out.name], ["winner"], axis=2),
    helper.make_node("ReduceMax", [out.name], ["score"], axes=[2]),
    helper.make_node("Cast", ["winner"], ["winner_float"], to=TensorProto.FLOAT),
    helper.make_node("Concat", ["winner_float", "score"], ["slidehand_top1"], axis=2),
])
out.name = "slidehand_top1"
out.type.tensor_type.shape.dim[2].dim_value = 2
onnx.checker.check_model(model)
dest.mkdir(parents=True, exist_ok=True)
(dest / name).write_bytes(model.SerializeToString(deterministic=True))
